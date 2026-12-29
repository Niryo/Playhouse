import Foundation

// Linux ports of the cases in PlayhouseUITests/PlayhouseUITests+Cases04.swift.
extension LinuxUIFixture {
    // case-contract: test_task_auto_pr_toggle_creates_pull_request_on_review | A working-state task card (In Progress, Blocked, or Waiting Response) with no linked pull request shows the pull-request-mode plugin's compact mode pill, and no manual PR button yet, closed on its current mode and defaulting to Manual; clicking it slides out Manual, PR, Green, and Merge, and choosing one selects it and folds the pill back onto it. The pill stays beside linked pull requests so autopilot and merge remain switchable, and beside the manual PR button of a task in Review with no pull request. The mode is the plugin's own state keyed by task id, not a property of the task: a new task has no saved mode and is in Manual mode, choosing Manual clears the saved mode, every other choice (PR included) is saved and reflected across a fresh read, and a saved value no mode knows reads as Manual. When a turn completes in PR mode, the plugin creates the task's pull request on the way to Review with no user click, exactly once. Choosing Merge for that task in Review is a change the plugin acts on at once: it merges the green pull request with no other command, and the task stays in Review. In Manual mode, a new task's default, the task reaches Review with no pull request, and the existing manual PR button, shown beside the mode pill on Manual, still creates it afterward unchanged. Every new task starts in Manual mode, whatever mode another task was left in. Creating a pull request with --if-needed for an unknown task is rejected. A task saved before the mode was the plugin's keeps its old Manual, Green, or Merge choice: the bridge imports it once into the plugin's state at its next request (a mode already chosen in the plugin wins, and PR imports nothing), and its card's pill shows it. In the same request, once, each task saved while PR was the default that still has no mode of its own gets PR saved as its own, so existing tasks keep opening their pull request on Review and their pill shows PR; a task created afterward still starts in Manual. Once the task has run and left In Progress, its board card keeps the total running time after its date (the task record's totalInProgressSeconds is above zero, and a task that never ran reports zero).
    func test_task_auto_pr_toggle_creates_pull_request_on_review() throws {
        codexFixtureExecutable = try makeCodexFixture(emptyQuestions: false).path
        let ghEnvironment = try makeGitHubStateFixture(expectedNumbers: [])
        try launchApp(defaultParent: fixture.parent.path, environmentOverrides: ghEnvironment)
        let created = try unwrap(try runCLI([
            "task", "create", "--title", "Auto PR toggle UI", "--prompt", Self.fixtureTaskPrompt, "--repo", fixture.primary.path,
            "--merge-target", "\(fixture.primary.path)=main",
        ])["result"] as? [String: Any], "the created task")
        let taskID = try unwrap(created["id"] as? String, "the task id")
        _ = try waitFor("task-card-\(taskID)", timeout: .seconds(5))
        let pillID = "task-pr-mode-\(taskID)"
        // A Backlog task in a repository shows the pill while hovered, so its mode can be preset; no create button yet.
        try hover(waitFor("task-card-\(taskID)"))
        _ = try waitFor(pillID, timeout: .seconds(5)) { $0.value == "manual" }
        try assert(try query("task-create-pr-\(taskID)") == nil, "A Backlog task has no manual PR button yet.")

        try openTask(named: "Auto PR toggle UI")
        try completeCurrentTaskWithFixtureAnswers(taskTitle: "Auto PR toggle UI", whileTurnHeld: {
            try self.click(self.waitFor("back-to-board-button"))
            let pill = try self.waitFor(pillID, timeout: .seconds(5))
            try self.assert(try self.query("task-create-pr-\(taskID)") == nil, "The mode pill replaces the manual PR button while the task is in progress.")
            try self.assert(pill.height >= 30, "The closed pill should keep a comfortable hit target: \(pill.bounds)")
            let durationID = "task-working-duration-\(taskID)"
            // The time ticks every second, so it's read as it is rather than waited on to hold still.
            _ = try self.waitFor("task-card-\(taskID)")
            let duration = try self.unwrap(try self.query(durationID), "the working duration")
            try self.assert(pill.top >= duration.bottom, "The mode pill should sit below the working-duration time row: \(pill.bounds) vs \(duration.bounds)")
            // The time grows as it ticks ("9s" to "10s"); a stale layout kept the narrower width and truncated it to "…".
            let firstDuration = self.pluginText(duration)
            if firstDuration.count < 3 {
                try self.waitUntil(timeout: .seconds(15), "The working time should grow as it ticks, from \(firstDuration).") {
                    self.pluginText(try self.query(durationID)).count > firstDuration.count
                }
            } else if firstDuration.hasSuffix("s") {
                // Under a minute the time reads in seconds and changes every second, wherever it is.
                try self.waitUntil(timeout: .seconds(4), "The working time should tick from \(firstDuration).") {
                    self.pluginText(try self.query(durationID)) != firstDuration
                }
            }
            try self.waitUntil(timeout: .seconds(3), "The working time, grown from \(firstDuration), should keep its full width") {
                guard let current = try self.query(durationID) else { return false }
                return Double(current.width) >= (try self.renderedTextWidth(self.pluginText(current), size: 10)).rounded(.up) - 1
            }
            try self.assert(pill.value == "manual", "The closed pill shows the current mode, defaulting to Manual: \(String(describing: pill.value))")
            try self.assert(try self.query("task-pr-mode-merge-\(taskID)") == nil, "A closed pill shows only the current mode.")
            try self.assert(try self.taskRecord(id: taskID)?["pullRequestMode"] == nil, "The mode is the plugin's state, not a property of the task.")
            try self.assert(try self.pullRequestMode(taskID: taskID) == nil, "A new task has no saved mode, so it is in Manual mode.")
            try self.attach("Working task shows the closed mode pill on Manual")
            try self.attach("Closed mode pill on Manual, the default (card)", elementID: "task-card-\(taskID)")

            try self.click(pill)
            for mode in ["manual", "pr", "autopilot", "merge"] {
                let option = try self.waitFor("task-pr-mode-\(mode)-\(taskID)", timeout: .seconds(5))
                try self.assert(option.height >= 30, "Each mode should keep a comfortable hit target: \(mode) \(option.bounds)")
            }
            try self.assert(try self.waitFor("task-pr-mode-manual-\(taskID)").value == "selected", "Manual is selected in the open pill")
            _ = try self.settledPillOption("merge", taskID: taskID)
            try self.attach("Clicking the pill slides out Manual, PR, Green, and Merge")
            try self.attach("The open pill offers Manual, PR, Green, and Merge (card)", elementID: "task-card-\(taskID)")
            // Choosing the current mode again just folds the pill.
            try self.click(self.settledPillOption("manual", taskID: taskID))
            try self.waitUntil(timeout: .seconds(5), "Choosing the current mode should fold the pill.") {
                try self.query(pillID)?.value == "manual" && self.query("task-pr-mode-merge-\(taskID)") == nil
            }
            try self.assert(try self.pullRequestMode(taskID: taskID) == nil, "Choosing the current mode saves nothing.")

            try self.click(self.waitFor(pillID))
            try self.click(self.settledPillOption("autopilot", taskID: taskID))
            try self.waitForSavedPullRequestMode("autopilot", taskID: taskID, "Choosing Green should persist immediately in the plugin's state.")
            try self.waitUntil(timeout: .seconds(5), "Choosing a mode should fold the pill back onto it.") {
                try self.query(pillID)?.value == "autopilot" && self.query("task-pr-mode-merge-\(taskID)") == nil
            }
            try self.attach("Choosing Green folds the pill back onto Green")
            try self.selectPullRequestMode("manual", taskID: taskID)
            // Manual is the default, so choosing it clears the saved mode.
            try self.waitForSavedPullRequestMode(nil, taskID: taskID, "Choosing Manual should clear the saved mode immediately.")
            // PR is no longer the default, so choosing it is saved.
            try self.selectPullRequestMode("pr", taskID: taskID)
            try self.waitForSavedPullRequestMode("pr", taskID: taskID, "Choosing PR should persist immediately in the plugin's state.")
            // A saved value no mode knows reads as the default: the pill moves from PR to Manual.
            try self.setPullRequestMode("sometimes", taskID: taskID)
            _ = try self.waitFor(pillID, timeout: .seconds(5)) { $0.value == "manual" }
            try self.selectPullRequestMode("pr", taskID: taskID)
            try self.waitForSavedPullRequestMode("pr", taskID: taskID, "Choosing PR again saves it over the unknown value.")
            try self.attach("Choosing PR in the mode control persists")
            try self.attach("Closed mode pill on PR, chosen (card)", elementID: "task-card-\(taskID)")

            let record = try self.unwrap((self.taskRecord(id: taskID)?["repositoryWorktrees"] as? [[String: Any]])?.first, "the repository")
            let worktree = URL(fileURLWithPath: try self.unwrap(record["worktreePath"] as? String, "the worktree"), isDirectory: true)
            let remoteRoot = self.dataDirectory.appendingPathComponent("auto-pr-remotes", isDirectory: true)
            try self.assert(!FileManager.default.fileExists(atPath: remoteRoot.path), "Each UI case should start with an isolated bare remote fixture.")
            try FileManager.default.createDirectory(at: remoteRoot, withIntermediateDirectories: true)
            try LinuxWorkspaceFixture.ownerContents.write(to: remoteRoot.appendingPathComponent(LinuxWorkspaceFixture.ownerMarker), atomically: true, encoding: .utf8)
            let remote = remoteRoot.appendingPathComponent("repository-0.git", isDirectory: true)
            try FileManager.default.createDirectory(at: remote, withIntermediateDirectories: true)
            try self.runGit(remote, "init", "--bare")
            try self.runGit(worktree, "remote", "add", "origin", remote.path)
            try self.runGit(worktree, "push", "origin", "main")
            // GitHub rejects a pull request whose branch has no commits.
            try "Auto PR task change.\n".write(to: worktree.appendingPathComponent("task-change.txt"), atomically: true, encoding: .utf8)

            try self.openTask(named: "Auto PR toggle UI")
        })
        try waitUntil(timeout: .seconds(15), "Auto PR should create the pull request itself once the task reaches Review.") {
            (try? self.taskRecord(id: taskID)?["repositoryWorktrees"] as? [[String: Any]])?.first?["pullRequestNumber"] != nil
        }
        try click(waitFor("back-to-board-button"))
        _ = try waitFor("task-pr-link-\(taskID)-501", timeout: .seconds(10))
        try assert(try query(pillID) != nil, "The mode pill stays beside the linked PR so autopilot and merge remain switchable.")
        try assert(try waitFor(pillID).value == "pr", "The pill shows PR")
        try assert((try taskRecord(id: taskID)?["totalInProgressSeconds"] as? Double ?? 0) > 0, "A task that left In Progress keeps the time it ran.")
        let keptTime = pluginText(try query("task-created-time-\(taskID)"))
        try assert(keptTime.contains(" total"), "The card keeps the task's total running time after it leaves In Progress: \(keptTime)")
        try attach("Auto PR created the pull request automatically once the task reached Review")
        try attach("Auto PR created the pull request automatically once the task reached Review (card)", elementID: "task-card-\(taskID)")

        // Choosing Merge for a task in Review is a change the plugin acts on at once:
        // it follows the green pull request and merges it, with no other click.
        let stateURL = URL(fileURLWithPath: try unwrap(ghEnvironment["PLAYHOUSE_E2E_GH_STATE_PATH"]))
        try "501=unmerged\n501.checks=success\n501.threads=0\n".write(to: stateURL, atomically: true, encoding: .utf8)
        try selectPullRequestMode("merge", taskID: taskID)
        _ = try waitFor("task-complete-merged-pr-\(taskID)", timeout: .seconds(20))
        try assert(try taskRecord(id: taskID)?["status"] as? String == "Review", "Merging leaves the task in Review.")
        try attach("Choosing Merge in Review merged the green pull request")
        try attach("Choosing Merge in Review merged the green pull request (card)", elementID: "task-card-\(taskID)")

        let defaultPR = try unwrap(try runCLI(["task", "create", "--title", "Default PR mode UI", "--prompt", Self.fixtureTaskPrompt, "--root", fixture.primary.path])["result"] as? [String: Any], "the default task")
        let pullRequestTaskID = try unwrap(defaultPR["id"] as? String, "its id")
        try assert(try pullRequestMode(taskID: pullRequestTaskID) == nil, "A new task should start in Manual mode.")
        try setPullRequestMode("pr", taskID: pullRequestTaskID)
        let afterOn = try unwrap(try runCLI(["task", "create", "--title", "Default PR mode after on UI", "--prompt", Self.fixtureTaskPrompt, "--root", fixture.primary.path])["result"] as? [String: Any], "the later task")
        try assert(try pullRequestMode(taskID: try unwrap(afterOn["id"] as? String)) == nil, "A task created after switching another task to PR should still start in Manual mode.")
        try assert(try pullRequestMode(taskID: pullRequestTaskID) == "pr", "The chosen task keeps PR")

        let manualCreated = try unwrap(try runCLI([
            "task", "create", "--title", "Manual PR toggle UI", "--prompt", Self.fixtureTaskPrompt, "--repo", fixture.secondary.path,
            "--merge-target", "\(fixture.secondary.path)=main",
        ])["result"] as? [String: Any], "the manual task")
        let manualTaskID = try unwrap(manualCreated["id"] as? String, "its id")
        // A new task, with no mode chosen, is in Manual mode.
        try assert(try pullRequestMode(taskID: manualTaskID) == nil, "The manual task has no saved mode")
        let missing = try runCLI(["task", "pr", "create", "00000000-0000-0000-0000-000000000000", "--if-needed"], expectedStatus: 3)
        try assert((missing["error"] as? [String: Any])?["code"] as? String == "not_found", "An unknown task is not_found: \(missing)")
        try openTask(named: "Manual PR toggle UI")
        try completeCurrentTaskWithFixtureAnswers(taskTitle: "Manual PR toggle UI")
        try click(waitFor("back-to-board-button"))
        try assert(try taskRecord(id: manualTaskID)?["status"] as? String == "Review", "The manual task reaches Review")
        try assert((try taskRecord(id: manualTaskID)?["repositoryWorktrees"] as? [[String: Any]])?.first?["pullRequestNumber"] == nil, "In Manual mode, the default, reaching Review must not create a pull request by itself.")
        try waitUntil(timeout: .seconds(15), "A new task reaches Review in Manual mode.") {
            ((try? self.diagnosticEvents()) ?? []).contains { $0["event"] as? String == "plugin.pull_request_mode.review" && $0["taskID"] as? String == manualTaskID && $0["mode"] as? String == "manual" }
        }
        let manualButton = try waitFor("task-create-pr-\(manualTaskID)", timeout: .seconds(5))
        let manualPill = try waitFor("task-pr-mode-\(manualTaskID)", timeout: .seconds(5))
        try assert(manualPill.value == "manual", "The pill beside the PR button shows the task's Manual mode.")
        try assert(manualPill.top < manualButton.bottom && manualButton.top < manualPill.bottom,
                   "The pill and the PR button share the card's bottom row: \(manualPill.bounds) vs \(manualButton.bounds)")
        let manualRecord = try unwrap((try taskRecord(id: manualTaskID)?["repositoryWorktrees"] as? [[String: Any]])?.first, "the manual repository")
        let manualWorktree = URL(fileURLWithPath: try unwrap(manualRecord["worktreePath"] as? String, "its worktree"), isDirectory: true)
        let manualRemoteRoot = dataDirectory.appendingPathComponent("manual-pr-remotes", isDirectory: true)
        try FileManager.default.createDirectory(at: manualRemoteRoot, withIntermediateDirectories: true)
        try LinuxWorkspaceFixture.ownerContents.write(to: manualRemoteRoot.appendingPathComponent(LinuxWorkspaceFixture.ownerMarker), atomically: true, encoding: .utf8)
        let manualRemote = manualRemoteRoot.appendingPathComponent("repository-0.git", isDirectory: true)
        try FileManager.default.createDirectory(at: manualRemote, withIntermediateDirectories: true)
        try runGit(manualRemote, "init", "--bare")
        try runGit(manualWorktree, "remote", "add", "origin", manualRemote.path)
        try runGit(manualWorktree, "push", "origin", "main")
        try "Manual PR task change.\n".write(to: manualWorktree.appendingPathComponent("task-change.txt"), atomically: true, encoding: .utf8)
        let revealedButton = try revealOnBoard("task-create-pr-\(manualTaskID)")
        try attach("Review card shows the manual PR button beside the mode pill")
        try attach("Manual PR button beside the mode pill (card)", elementID: "task-card-\(manualTaskID)")
        try click(revealedButton)
        _ = try waitFor("task-pr-link-\(manualTaskID)-502", timeout: .seconds(10))

        // A task saved before the mode was the plugin's kept Merge in its own columns: the bridge
        // imports it once into the plugin's state at its next request, and the card's pill shows it.
        let legacy = try unwrap(try runCLI([
            "task", "create", "--title", "Legacy PR mode UI", "--prompt", Self.fixtureTaskPrompt, "--repo", fixture.primary.path,
        ])["result"] as? [String: Any], "the legacy task")
        let legacyID = try unwrap(legacy["id"] as? String, "its id")
        // A task saved while PR was the default, with no mode of its own, keeps PR.
        let pinned = try unwrap(try runCLI([
            "task", "create", "--title", "Pre-Manual default UI", "--prompt", Self.fixtureTaskPrompt, "--repo", fixture.primary.path,
        ])["result"] as? [String: Any], "the pinned task")
        let pinnedID = try unwrap(pinned["id"] as? String, "its id")
        try assert(try pullRequestMode(taskID: pinnedID) == nil, "The pinned task has no mode yet")
        terminateApp()
        let seeding = """
            import sqlite3, sys
            database = sqlite3.connect(sys.argv[1])
            print(database.execute("UPDATE board_tasks SET pullRequestAutopilot = 1, pullRequestAutoMerge = 1, statusRawValue = 'In Progress' WHERE title = 'Legacy PR mode UI'").rowcount)
            print(database.execute("UPDATE board_tasks SET statusRawValue = 'In Progress' WHERE title = 'Pre-Manual default UI'").rowcount)
            database.commit()
            """
        let seeded = String(decoding: try command("/usr/bin/python3", ["-c", seeding, dataDirectory.appendingPathComponent("Playhouse-v3.sqlite").path]), as: UTF8.self)
        try assert(seeded.split(whereSeparator: \.isNewline) == ["1", "1"], "Seed the legacy Merge columns of the real task row, and start both tasks so their cards show the pill: \(seeded)")
        // Forget the import, and keeping PR for existing tasks, the way the CLI case does: an external
        // delete that the bridge reads at its next request. A first launch since Manual became the default runs both.
        func passes(_ event: String) -> Int { ((try? diagnosticEvents()) ?? []).filter { $0["event"] as? String == event }.count }
        let importsBefore = passes("plugin.pull_request_mode.imported")
        let pinsBefore = passes("plugin.pull_request_mode.pinned")
        for flag in ["legacyPullRequestModesImported", "existingTaskPullRequestModesPinned"] {
            try deletePreference(flag)
        }
        var imported: [String: Any]?
        try waitUntil(timeout: .seconds(10), "The import and keeping PR for existing tasks both ran again once their flags were forgotten.") {
            imported = (try? self.runCLI(["plugin", "state", "--id", "pull-request-mode"]))?["result"] as? [String: Any]
            return passes("plugin.pull_request_mode.imported") > importsBefore && passes("plugin.pull_request_mode.pinned") > pinsBefore
        }
        try assert(passes("plugin.pull_request_mode.imported") == importsBefore + 1, "The import runs once.")
        try assert(passes("plugin.pull_request_mode.pinned") == pinsBefore + 1, "Keeping PR for existing tasks runs once.")
        try assert((imported?["state"] as? [String: Any])?[legacyID] as? String == "merge", "The legacy Merge columns import as the plugin's state.")
        try assert((imported?["state"] as? [String: Any])?[pinnedID] as? String == "pr", "A task saved while PR was the default keeps PR as its own mode.")
        try relaunchApp(environmentOverrides: ghEnvironment)
        try assert(try taskRecord(id: legacyID)?["status"] as? String == "In Progress", "The legacy task is In Progress")
        _ = try waitFor("task-pr-mode-\(legacyID)", timeout: .seconds(10))
        _ = try waitFor("task-pr-mode-\(legacyID)", timeout: .seconds(5)) { $0.value == "merge" }
        try revealOnBoard("task-pr-mode-\(legacyID)")
        try attach("Imported legacy Merge mode on the card", elementID: "task-card-\(legacyID)")
        _ = try waitFor("task-pr-mode-\(pinnedID)", timeout: .seconds(10))
        _ = try waitFor("task-pr-mode-\(pinnedID)", timeout: .seconds(5)) { $0.value == "pr" }
        try revealOnBoard("task-pr-mode-\(pinnedID)")
        try attach("A task saved while PR was the default keeps PR", elementID: "task-card-\(pinnedID)")
        let fresh = try unwrap(try runCLI(["task", "create", "--title", "Fresh after migration UI", "--prompt", Self.fixtureTaskPrompt])["result"] as? [String: Any], "the fresh task")
        try assert(try pullRequestMode(taskID: try unwrap(fresh["id"] as? String)) == nil, "A task created afterward still starts in Manual.")
    }
    // case-contract: test_pull_request_mode_chosen_in_review_opens_pull_request | A task that reached Review in Manual mode with no pull request gets one when another mode is chosen for it in Review, with no click: choosing a mode there does what reaching Review in it would. While its branch can't be published (no Git remote), choosing Green opens nothing and records the failure, and a Green pass that then finds no linked pull request (here on focus) records that and stops instead of polling. Once the branch is publishable, choosing PR opens the pull request exactly once and starts no autopilot pass, and choosing Merge afterward opens no second one and merges the green pull request; the task stays in Review.
    func test_pull_request_mode_chosen_in_review_opens_pull_request() throws {
        codexFixtureExecutable = try makeCodexFixture(emptyQuestions: false).path
        var ghEnvironment = try makeGitHubStateFixture(expectedNumbers: []).merging(Self.prCheckCooldownEnvironment) { $1 }
        ghEnvironment["PLAYHOUSE_E2E_PR_AUTOPILOT_POLL_SECONDS"] = "2"
        try launchApp(defaultParent: fixture.parent.path, environmentOverrides: ghEnvironment)
        let created = try unwrap(try runCLI([
            "task", "create", "--title", "PR mode chosen in Review UI", "--prompt", Self.fixtureTaskPrompt, "--repo", fixture.primary.path,
            "--merge-target", "\(fixture.primary.path)=main",
        ])["result"] as? [String: Any], "the created task")
        let taskID = try unwrap(created["id"] as? String, "the task id")
        func events(_ name: String, _ fields: [String: String] = [:]) -> [[String: Any]] {
            ((try? self.diagnosticEvents()) ?? []).filter { event in
                event["event"] as? String == name && event["taskID"] as? String == taskID
                    && fields.allSatisfy { event[$0.key] as? String == $0.value }
            }
        }
        let createLogURL = URL(fileURLWithPath: try unwrap(ghEnvironment["PLAYHOUSE_E2E_GH_CREATE_LOG"]))
        let createdNumbers = {
            ((try? String(contentsOf: createLogURL, encoding: .utf8)) ?? "").split(separator: "\n")
                .filter { $0.hasPrefix("created\t") }.compactMap { $0.split(separator: "\t").last.map(String.init) }
        }

        try openTask(named: "PR mode chosen in Review UI")
        try completeCurrentTaskWithFixtureAnswers(taskTitle: "PR mode chosen in Review UI")
        try click(waitFor("back-to-board-button"))
        try assert(try taskRecord(id: taskID)?["status"] as? String == "Review", "The task reaches Review")
        try waitUntil(timeout: .seconds(15), "The task reaches Review in Manual mode.") { !events("plugin.pull_request_mode.review", ["mode": "manual"]).isEmpty }
        _ = try waitFor("task-create-pr-\(taskID)", timeout: .seconds(5))
        try revealOnBoard("task-card-\(taskID)")
        try attach("Review task with no pull request, in Manual mode")
        try attach("Review task with no pull request, in Manual mode (card)", elementID: "task-card-\(taskID)")

        // The branch has no remote to publish to: choosing Green tries to open the pull
        // request, records why it couldn't, and follows nothing.
        try selectPullRequestMode("autopilot", taskID: taskID)
        try waitUntil(timeout: .seconds(15), "Choosing Green in Review tries to open the pull request.") { !events("task.review.auto_pr.failed", ["trigger": "mode"]).isEmpty }
        try assert(!events("plugin.pull_request_mode.chosen", ["mode": "autopilot"]).isEmpty, "Choosing Green is recorded")
        try assert(createdNumbers() == [], "No pull request was created: \(createdNumbers())")
        try assert(events("plugin.pull_request_mode.follow").isEmpty, "A pull request that couldn't be opened isn't followed.")
        // A Green pass with no linked pull request (here on focus) stops: nothing it can
        // poll for would link one.
        try activateOtherAppThenReturn()
        try waitUntil(timeout: .seconds(15), "A pass with no linked pull request says so.") { !events("plugin.pull_request_mode.no_pull_request", ["trigger": "focus"]).isEmpty }
        try assert(events("plugin.pull_request_mode.followed", ["trigger": "focus"]).last?["action"] as? String == "inactive", "The focus pass is inactive")
        try assert(staysFalse(for: 5) { !events("plugin.pull_request_mode.follow", ["trigger": "poll"]).isEmpty }, "A pass with no linked pull request isn't polled again.")
        try assert(try query("task-create-pr-\(taskID)") != nil, "The task still has no pull request.")
        try revealOnBoard("task-card-\(taskID)")
        try attach("Green chosen while the branch can't be published: still no pull request")
        try attach("Green chosen while the branch can't be published: still no pull request (card)", elementID: "task-card-\(taskID)")

        let record = try unwrap((try taskRecord(id: taskID)?["repositoryWorktrees"] as? [[String: Any]])?.first, "the repository")
        let worktree = URL(fileURLWithPath: try unwrap(record["worktreePath"] as? String, "the worktree"), isDirectory: true)
        let remoteRoot = dataDirectory.appendingPathComponent("mode-in-review-remotes", isDirectory: true)
        try FileManager.default.createDirectory(at: remoteRoot, withIntermediateDirectories: true)
        try LinuxWorkspaceFixture.ownerContents.write(to: remoteRoot.appendingPathComponent(LinuxWorkspaceFixture.ownerMarker), atomically: true, encoding: .utf8)
        let remote = remoteRoot.appendingPathComponent("repository-0.git", isDirectory: true)
        try FileManager.default.createDirectory(at: remote, withIntermediateDirectories: true)
        try runGit(remote, "init", "--bare")
        try runGit(worktree, "remote", "add", "origin", remote.path)
        try runGit(worktree, "push", "origin", "main")
        // GitHub rejects a pull request whose branch has no commits.
        try "Mode chosen in Review change.\n".write(to: worktree.appendingPathComponent("task-change.txt"), atomically: true, encoding: .utf8)

        // Choosing PR in Review opens the pull request with no other click, and follows nothing.
        try selectPullRequestMode("pr", taskID: taskID)
        _ = try waitFor("task-pr-link-\(taskID)-501", timeout: .seconds(60))
        try assert(createdNumbers() == ["501"], "PR 501 is created once: \(createdNumbers())")
        try assert(try taskRecord(id: taskID)?["status"] as? String == "Review", "The task stays in Review")
        try assert(events("plugin.pull_request_mode.follow", ["trigger": "mode"]).isEmpty, "PR mode opens the pull request but doesn't follow it.")
        try revealOnBoard("task-card-\(taskID)")
        try attach("Choosing PR in Review opened the pull request")
        try attach("Choosing PR in Review opened the pull request (card)", elementID: "task-card-\(taskID)")

        // Choosing Merge afterward opens no second pull request and merges the green one.
        let stateURL = URL(fileURLWithPath: try unwrap(ghEnvironment["PLAYHOUSE_E2E_GH_STATE_PATH"]))
        try "501=unmerged\n501.checks=success\n501.threads=0\n".write(to: stateURL, atomically: true, encoding: .utf8)
        try selectPullRequestMode("merge", taskID: taskID)
        _ = try waitFor("task-complete-merged-pr-\(taskID)", timeout: .seconds(30))
        try assert(events("plugin.pull_request_mode.follow", ["trigger": "mode"]).last?["mode"] as? String == "merge", "Merge is followed on the mode change")
        try assert(createdNumbers() == ["501"], "The pull request is opened exactly once.")
        try assert(try taskRecord(id: taskID)?["status"] as? String == "Review", "Merging leaves the task in Review.")
        try revealOnBoard("task-card-\(taskID)")
        try attach("Choosing Merge in Review merged the green pull request")
        try attach("Choosing Merge in Review merged the green pull request (card)", elementID: "task-card-\(taskID)")
    }
    // case-contract: test_pull_request_mode_preset_in_backlog_merges_after_start | A Backlog card in a repository shows the pull-request-mode pill, closed on Manual and with no manual PR button, so a mode can be preset before the task starts; a Backlog card with no repository shows none. On a Backlog card that shows no installed task card plugin the pill sits on the card's time row, just before the Send arrow, and like the arrow shows only while the pointer is over the card; once the task has started, the card has no Send arrow and its pill is on a row of its own below the time. Choosing Merge on the Backlog card saves it in the plugin's state and does nothing else while the task waits: it opens and follows no pull request. `task pr mode <task-id>` prints the task's mode by the name the CLI takes (manual, pr, green or merge) with its label, and `task pr mode <task-id> set <mode>` saves what the pill saves: green is Green (stored as autopilot), manual removes the saved mode, and every other choice is kept across fresh reads; the board's pill follows each CLI change live. `task create --pr-mode merge` creates the task with Merge preset. An unknown task is not_found, and an unknown mode, for set or for task create --pr-mode (which then creates no task), is invalid_argument. The chat and task agents' help lists task pr mode and task create --pr-mode. Started with Merge preset, the task keeps its mode through In Progress, and on reaching Review the plugin opens its pull request exactly once and merges it once green with no other command, leaving the task in Review. A Backlog task preset to Merge that depends on it starts by itself once that pull request has merged and keeps its Merge mode.
    func test_pull_request_mode_preset_in_backlog_merges_after_start() throws {
        codexFixtureExecutable = try makeCodexFixture(emptyQuestions: false).path
        let gh = try makeGitHubStateFixture(expectedNumbers: [])
        var environment = gh.merging(try installClaudeFixture(named: "claude-fixture-ui-preset-mode")) { $1 }.merging(Self.prCheckCooldownEnvironment) { $1 }
        environment["PLAYHOUSE_E2E_PR_AUTOPILOT_POLL_SECONDS"] = "2"
        // The dependent's own turn, which the merge starts, completes by itself.
        environment["PLAYHOUSE_E2E_CLAUDE_FIXTURE_REPORT_OUTCOME"] = "1"
        // The pull request the task will open is green from the start.
        try "501=unmerged\n501.checks=success\n501.threads=0\n".write(
            to: URL(fileURLWithPath: try unwrap(gh["PLAYHOUSE_E2E_GH_STATE_PATH"], "gh state")), atomically: true, encoding: .utf8)
        try launchApp(defaultParent: fixture.parent.path, environmentOverrides: environment)
        let createLogURL = URL(fileURLWithPath: try unwrap(gh["PLAYHOUSE_E2E_GH_CREATE_LOG"], "gh create log"))
        let createLog = { (try? String(contentsOf: createLogURL, encoding: .utf8)) ?? "" }
        let createdNumbers = { createLog().split(separator: "\n").filter { $0.hasPrefix("created\t") }.compactMap { $0.split(separator: "\t").last.map(String.init) } }
        func events(_ name: String, _ taskID: String, _ fields: [String: String] = [:]) -> [[String: Any]] {
            ((try? self.diagnosticEvents()) ?? []).filter { event in
                event["event"] as? String == name && event["taskID"] as? String == taskID && fields.allSatisfy { event[$0.key] as? String == $0.value }
            }
        }
        func cliMode(_ taskID: String) throws -> String? {
            (try runCLI(["task", "pr", "mode", taskID])["result"] as? [String: Any])?["mode"] as? String
        }
        func error(_ response: [String: Any]) -> String? { (response["error"] as? [String: Any])?["code"] as? String }

        try assert(error(try runCLI(["task", "pr", "mode", "00000000-0000-0000-0000-000000000000"], expectedStatus: 3)) == "not_found", "An unknown task is not_found")
        try assert(error(try runCLI([
            "task", "create", "--title", "Unknown preset mode UI", "--prompt", Self.fixtureTaskPrompt, "--repo", fixture.primary.path, "--pr-mode", "sometimes",
        ], expectedStatus: 2)) == "invalid_argument", "An unknown --pr-mode is invalid_argument")
        try assert(!(try tasksFromBoardList().contains { $0["title"] as? String == "Unknown preset mode UI" }), "A create with an unknown mode creates no task.")

        let taskID = try unwrap((try runCLI([
            "task", "create", "--title", "Preset PR mode UI", "--prompt", Self.fixtureTaskPrompt, "--repo", fixture.primary.path,
            "--merge-target", "\(fixture.primary.path)=main",
        ])["result"] as? [String: Any])?["id"] as? String, "the task id")
        let noRepositoryID = try unwrap((try runCLI([
            "task", "create", "--title", "Preset PR mode no repository UI", "--prompt", Self.fixtureTaskPrompt, "--root", fixture.primary.path,
        ])["result"] as? [String: Any])?["id"] as? String, "the task id")
        let cardID = "task-card-\(taskID)", pillID = "task-pr-mode-\(taskID)"
        _ = try waitFor(cardID, timeout: .seconds(10))
        _ = try waitFor("task-card-\(noRepositoryID)", timeout: .seconds(10))
        try revealOnBoard(cardID)
        // Like the Send arrow, the Backlog card's pill shows only while the pointer is over the card.
        try hover(waitFor(cardID))
        _ = try waitFor(pillID, timeout: .seconds(10))
        try hover(waitFor("task-card-\(noRepositoryID)"))
        try waitForAbsence(pillID, timeout: .seconds(5))
        try assert(try query("task-start-button-\(taskID)") == nil, "A Backlog card's Send arrow is hidden while the pointer is off the card.")
        try attach("Backlog card hides the mode pill until hovered", elementID: cardID)
        try hover(waitFor(cardID))
        _ = try waitFor(pillID, timeout: .seconds(10)) { $0.value == "manual" }
        try assert(try query("task-create-pr-\(taskID)") == nil, "A Backlog card has no manual PR button.")
        try assert(try query("task-pr-mode-\(noRepositoryID)") == nil, "A Backlog card with no repository shows no mode pill.")
        try assert(try query("task-pr-mode-merge-\(taskID)") == nil, "The Backlog card's pill starts closed.")
        try assert(try cliMode(taskID) == "manual", "A new task is in Manual mode")
        try attach("Hovered Backlog card shows the mode pill on Manual", elementID: cardID)

        // Chosen on the Backlog card, Merge is only saved: nothing opens or follows a pull request yet.
        try click(waitFor(pillID))
        for mode in ["manual", "pr", "autopilot", "merge"] {
            _ = try waitFor("task-pr-mode-\(mode)-\(taskID)", timeout: .seconds(5))
        }
        let merge = try settledPillOption("merge", taskID: taskID)
        try attach("Backlog card's open pill offers Manual, PR, Green and Merge", elementID: cardID)
        try click(merge)
        try waitUntil(timeout: .seconds(5), "Choosing Merge folds the pill onto it.") {
            try query(pillID)?.value == "merge" && query("task-pr-mode-manual-\(taskID)") == nil
        }
        try waitForSavedPullRequestMode("merge", taskID: taskID, "Merge is saved in the plugin's state.")
        try assert(try cliMode(taskID) == "merge", "task pr mode reads Merge")
        try assert(try taskRecord(id: taskID)?["status"] as? String == "Backlog", "The task stays in Backlog")
        try assert(staysFalse(for: 3) {
            !(events("plugin.pull_request_mode.chosen", taskID) + events("plugin.pull_request_mode.follow", taskID) + events("task.review.auto_pr.failed", taskID)).isEmpty
        }, "A mode preset in Backlog opens and follows nothing.")
        try assert(createdNumbers() == [], "No pull request was created: \(createdNumbers())")
        // On a Backlog card the pill sits on the time row, just before the Send arrow.
        try hover(waitFor(cardID))
        let send = try waitFor("task-start-button-\(taskID)", timeout: .seconds(5))
        let presetPill = try waitFor(pillID)
        try assert(abs(presetPill.midY - send.midY) < 4, "A Backlog card's pill shares the Send arrow's row: pill \(presetPill.bounds), send \(send.bounds)")
        try assert(presetPill.right <= send.left, "The pill sits before the Send arrow: pill \(presetPill.bounds), send \(send.bounds)")
        try attach("Backlog card preset to Merge", elementID: cardID)

        // The CLI saves what the pill saves, and the pill follows it live.
        try assert(error(try runCLI(["task", "pr", "mode", taskID, "set", "sometimes"], expectedStatus: 2)) == "invalid_argument", "An unknown mode is invalid_argument")
        for (name, stored, shown, label) in [("green", "autopilot", "autopilot", "Green"), ("pr", "pr", "pr", "PR"), ("manual", nil, "manual", "Manual"), ("merge", "merge", "merge", "Merge")] as [(String, String?, String, String)] {
            let chosen = try unwrap(try runCLI(["task", "pr", "mode", taskID, "set", name])["result"] as? [String: Any], "the chosen mode")
            try assert(chosen["mode"] as? String == name && chosen["label"] as? String == label, "set \(name) reports \(name), labelled \(label): \(chosen)")
            try assert(try pullRequestMode(taskID: taskID) == stored, "set \(name) saves what the card's pill saves.")
            try waitUntil(timeout: .seconds(10), "The Backlog card's pill follows set \(name) live.") { try query(pillID)?.value == shown }
            try assert(try cliMode(taskID) == name, "A fresh read reports \(name)")
        }
        try attach("Backlog card follows task pr mode set merge", elementID: cardID)

        // task create --pr-mode presets the mode; this task waits for the first one.
        let dependent = try unwrap((try runCLI([
            "task", "create", "--title", "Preset PR mode dependent UI", "--prompt", "Start the next step.", "--root", fixture.primary.path,
            "--provider", "claude", "--pr-mode", "merge",
        ])["result"] as? [String: Any])?["id"] as? String, "the dependent id")
        try assert(try pullRequestMode(taskID: dependent) == "merge", "task create --pr-mode merge presets Merge.")
        try assert(try cliMode(dependent) == "merge", "task pr mode reads the preset Merge")
        _ = try runCLI(["task", "dependency", "add", dependent, "--on", taskID])

        // The agents can preset modes: their help lists the commands.
        for audience in ["chat", "task"] {
            let help = String(decoding: try command(cliPath, ["help", "--for", audience], environment: baseEnvironment()), as: UTF8.self)
            for line in ["playhouse task pr mode <task-id>", "playhouse task pr mode <task-id> set <manual|pr|green|merge>", "[--pr-mode <manual|pr|green|merge>]"] {
                try assert(help.contains(line), "The \(audience) agent's help lists \(line).")
            }
        }

        try openTask(named: "Preset PR mode UI")
        try completeCurrentTaskWithFixtureAnswers(taskTitle: "Preset PR mode UI", whileTurnHeld: {
            try self.click(self.waitFor("back-to-board-button"))
            try self.assert(try self.taskRecord(id: taskID)?["status"] as? String == "In Progress", "The task is In Progress")
            _ = try self.waitFor(pillID, timeout: .seconds(10)) { $0.value == "merge" }
            try self.revealOnBoard(cardID)
            // Once started, the card has no Send arrow and its pill is back on a row of its own, below the time.
            try self.assert(try self.query("task-start-button-\(taskID)") == nil, "A started card has no Send arrow.")
            let timeText = try self.unwrap(try self.query("task-working-duration-\(taskID)") ?? self.query("task-created-time-\(taskID)"), "the started card's time")
            let startedPill = try self.waitFor(pillID)
            try self.assert(startedPill.top >= timeText.bottom, "A started card's pill sits on its own row below the time: pill \(startedPill.bounds), time \(timeText.bounds)")
            try self.attach("Started task keeps its preset Merge mode", elementID: cardID)
            let record = try self.unwrap((try self.taskRecord(id: taskID)?["repositoryWorktrees"] as? [[String: Any]])?.first, "the repository")
            let worktree = URL(fileURLWithPath: try self.unwrap(record["worktreePath"] as? String, "the worktree"), isDirectory: true)
            let remoteRoot = self.dataDirectory.appendingPathComponent("preset-mode-remotes", isDirectory: true)
            try FileManager.default.createDirectory(at: remoteRoot, withIntermediateDirectories: true)
            try LinuxWorkspaceFixture.ownerContents.write(to: remoteRoot.appendingPathComponent(LinuxWorkspaceFixture.ownerMarker), atomically: true, encoding: .utf8)
            let remote = remoteRoot.appendingPathComponent("repository-0.git", isDirectory: true)
            try FileManager.default.createDirectory(at: remote, withIntermediateDirectories: true)
            try self.runGit(remote, "init", "--bare")
            try self.runGit(worktree, "remote", "add", "origin", remote.path)
            try self.runGit(worktree, "push", "origin", "main")
            // GitHub rejects a pull request whose branch has no commits.
            try "Preset mode change.\n".write(to: worktree.appendingPathComponent("task-change.txt"), atomically: true, encoding: .utf8)
            try self.openTask(named: "Preset PR mode UI")
        })
        try click(waitFor("back-to-board-button"))
        try waitUntil(timeout: .seconds(15), "The task reaches Review in the Merge mode preset in Backlog.") {
            !events("plugin.pull_request_mode.review", taskID, ["mode": "merge"]).isEmpty
        }
        _ = try waitFor("task-complete-merged-pr-\(taskID)", timeout: .seconds(60))
        try assert(createLog().contains("merged\t501\t--squash"), "The green pull request was merged: \(createLog())")
        try assert(createdNumbers() == ["501"], "The pull request is opened exactly once: \(createdNumbers())")
        try assert(try taskRecord(id: taskID)?["status"] as? String == "Review", "Merging leaves the task in Review.")
        try revealOnBoard(cardID)
        try attach("Preset Merge task merged its pull request in Review", elementID: cardID)

        try waitUntil(timeout: .seconds(60), "The dependent starts by itself once the pull request merged.") {
            ["Review", "Waiting Response"].contains(try taskRecord(id: dependent)?["status"] as? String ?? "")
        }
        try assert(try taskRecord(id: dependent)?["dependenciesMetAt"] as? String != nil, "The dependent records when its dependencies were met")
        try assert(try cliMode(dependent) == "merge", "The dependent keeps its preset mode once started.")
        try attach("Preset Merge task merged and its dependent started")
    }
    // case-contract: test_task_pr_autopilot_fixes_red_pull_request_until_green | `task pr status` reports each linked PR's check state, failing check names, and a green, red, or pending health, and reads unresolved review threads only when asked (`--review-threads`, as every autopilot pass does), so a PR-mode card's probe never reads them; the board colours each linked PR number green, red, or blue by that health and keeps the mode pill beside linked PRs. `task pr autopilot` is one pass of the pull-request-mode plugin's Green mode, which the plugin runs for its Green tasks when they reach Review, when Green is chosen for a task in Review, and on focus; a pass leaves a task inactive unless it sits in Review with a linked pull request. With checks still running it sends no turn, and the plugin re-probes only those Green PRs on a slow poll until they settle. When checks fail or review threads are unresolved it sends one visible Playhouse autopilot fix turn through the task's provider that names the failing checks and unresolved threads, asks the model to judge every comment critically and to reply to and resolve each thread whether or not it changes code, states outside the editable Green prompt that an unresolved review thread keeps the pull request red until it is resolved on GitHub (a pull request without threads gets no such line), and allows waiting-response for blockers it cannot fix (such as a GitHub outage or a Jira ticket the user must add); the task is In Progress during that turn and returns to Review when it reports completed. Once the PR is green autopilot sends nothing, never merges it, and resets its loop guard, so the same red state returning later (picked up by the focus probe) is fixed again. A fix turn that reports waiting-response stops the loop until the user sends the task back to Review, after which autopilot may try the red PR once more; a red state unchanged since the last fix moves the task to Waiting Response with a reason instead of being sent again, and the CLI case also drives the five-attempt cap to its Waiting Response stop after a fresh set of attempts (`--reset-attempts`, as choosing the mode again passes). A check rerun counts only by its latest run, as on GitHub: a failure followed by a newer success reads green with no failing checks, a success followed by a newer failure reads red naming the check, and same-named checks from different workflows stay separate (one failing workflow still reads red, failing names listed once), as do commit status contexts by context and untimed entries by rollup order. The pull-request-mode plugin's service runs these passes itself and records each follow: when Green is chosen for a task in Review, when a Green task reaches Review, on the slow poll while checks run, and on focus through its throttle (the CLI case counts three focus events within the cooldown as one follow at once and one when it ends); each pass records its result, and a pass skipped because the turn that moved the task to Review still holds it is looked at again on the poll. A pass the plugin started (`--confirm-with pull-request-mode`) asks it again right before merging or sending a fix turn, so a Green task's `--merge` pass merges nothing and reports inactive, and `--confirm-with` with no plugin id is invalid_argument. A shared status probe (`task pr status --shared`, as the card's plugins probe) shares a probe already running, so two at once ask GitHub once, and reuses its answer for a few seconds, while an explicit read always asks GitHub and leaves the shared answer alone; creating a task's pull requests or running a pass forgets the shared answer, and a failed probe is not kept.
    func test_task_pr_autopilot_fixes_red_pull_request_until_green() throws {
        let executable = try makeCodexFixture(emptyQuestions: false)
        codexFixtureExecutable = executable.path
        var ghEnvironment = try makeGitHubStateFixture(expectedNumbers: []).merging(Self.prCheckCooldownEnvironment) { $1 }
        ghEnvironment["PLAYHOUSE_E2E_PR_AUTOPILOT_POLL_SECONDS"] = "2"
        let stateURL = URL(fileURLWithPath: try unwrap(ghEnvironment["PLAYHOUSE_E2E_GH_STATE_PATH"]))
        let callLogURL = URL(fileURLWithPath: try unwrap(ghEnvironment["PLAYHOUSE_E2E_GH_CALL_LOG"]))
        func setPullRequest(_ checks: String, threads: Int = 0) throws {
            try "801=unmerged\n801.checks=\(checks)\n801.threads=\(threads)\n".write(to: stateURL, atomically: true, encoding: .utf8)
        }
        let holdRelease = URL(fileURLWithPath: executable.path + ".hold-release")
        let turnActive = URL(fileURLWithPath: executable.path + ".turn-active")
        let turnRelease = URL(fileURLWithPath: executable.path + ".turn-release")
        defer {
            try? "Release the fixture turn.\n".write(to: turnRelease, atomically: true, encoding: .utf8)
            try? FileManager.default.removeItem(at: holdRelease)
        }
        try setPullRequest("pending")

        try launchApp(defaultParent: fixture.parent.path, environmentOverrides: ghEnvironment)
        let created = try unwrap(try runCLI([
            "task", "create", "--title", "PR autopilot UI", "--repo", fixture.primary.path,
            "--merge-target", "\(fixture.primary.path)=main", "--prompt", Self.fixtureTaskPrompt,
        ])["result"] as? [String: Any], "the created task")
        let taskID = try unwrap(created["id"] as? String, "the task id")
        // A PR-mode task, PR chosen rather than the default.
        try setPullRequestMode("pr", taskID: taskID)
        /// Holds the next autopilot fix turn, checks the task while it runs, then reports `outcome`.
        func driveAutopilotFixTurn(outcome: String, whileHeld: () throws -> Void) throws {
            try waitUntil(timeout: .seconds(20), "Autopilot should send a fix turn for the red pull request.") { FileManager.default.fileExists(atPath: turnActive.path) }
            try whileHeld()
            let reported = try runCLI(["task", "outcome", taskID, outcome])
            try assert((reported["result"] as? [String: Any])?["outcome"] as? String == outcome, "The outcome is recorded: \(reported)")
            try "Release the fixture turn.\n".write(to: turnRelease, atomically: true, encoding: .utf8)
            try waitUntil(timeout: .seconds(10), "The fix turn ends") { !FileManager.default.fileExists(atPath: turnActive.path) }
        }
        func lastUserMessage() throws -> String {
            let history = try unwrap(try runCLI(["conversation", "history", taskID])["result"] as? [String: Any], "the history")
            let messages = try unwrap(history["messages"] as? [[String: Any]], "the messages")
            return try unwrap(messages.last(where: { $0["role"] as? String == "user" })?["text"] as? String, "the last user message")
        }
        let missing = try runCLI(["task", "pr", "autopilot", "00000000-0000-0000-0000-000000000000"], expectedStatus: 3)
        try assert((missing["error"] as? [String: Any])?["code"] as? String == "not_found", "An unknown task is not_found")
        try openTask(named: "PR autopilot UI")
        try completeCurrentTaskWithFixtureAnswers(taskTitle: "PR autopilot UI")
        try click(waitFor("back-to-board-button"))
        _ = try waitFor("task-card-\(taskID)", timeout: .seconds(10))
        terminateApp()
        try seedTaskPullRequest(taskID: taskID, number: 801, url: "https://github.com/playhouse-test/fixture/pull/801")

        // A shared probe (as the card's plugins make on focus and on moves) shares a running
        // probe and reuses its answer for a while; an explicit read always asks. The window
        // is closed here so only these reads reach GitHub.
        var cacheEnvironment = ghEnvironment
        cacheEnvironment["PLAYHOUSE_E2E_PR_STATUS_CACHE_SECONDS"] = "60"
        let probes = { (try? String(contentsOf: callLogURL, encoding: .utf8))?.components(separatedBy: "\n").filter { $0 == "801" }.count ?? 0 }
        func health(_ arguments: [String]) throws -> String? {
            (try runCLI(["task", "pr", "status", taskID] + arguments, extraEnvironment: cacheEnvironment)["result"] as? [[String: Any]])?.first?["health"] as? String
        }
        // Start from no shared answer: the card's probes before the window closed may have left one,
        // and this 60-second cache life would reuse it. With PR 801 linked, nothing is created.
        _ = try runCLI(["task", "pr", "create", taskID, "--if-needed"], extraEnvironment: cacheEnvironment)
        try Data().write(to: callLogURL, options: .atomic)
        try setPullRequest("failure")
        let together = DispatchGroup()
        final class Reads: @unchecked Sendable { let lock = NSLock(); var healths: [String] = [] }
        let reads = Reads()
        let sharedEnvironment = cacheEnvironment
        for _ in 0..<2 {
            DispatchQueue.global().async(group: together) {
                let read = (try? self.runCLI(["task", "pr", "status", taskID, "--shared"], extraEnvironment: sharedEnvironment)["result"] as? [[String: Any]])?.first?["health"] as? String
                reads.lock.lock(); reads.healths.append(read ?? "none"); reads.lock.unlock()
            }
        }
        try assert(together.wait(timeout: .now() + 60) == .success, "Both shared probes finish")
        try assert(reads.healths == ["red", "red"], "Both shared probes read red: \(reads.healths)")
        try assert(probes() == 1, "Two shared probes at once ask GitHub once: \(probes())")
        try setPullRequest("success")
        try assert(try health(["--shared"]) == "red", "A shared probe within the cache's life reuses the answer.")
        try assert(probes() == 1, "The reused answer asks nothing")
        try assert(try health([]) == "green", "An explicit read always asks GitHub.")
        try assert(probes() == 2, "The explicit read asked GitHub")
        try assert(try health(["--shared"]) == "red", "An explicit read leaves the shared answer alone.")
        _ = try runCLI(["task", "pr", "create", taskID, "--if-needed"], extraEnvironment: cacheEnvironment)
        try assert(try health(["--shared"]) == "green", "Creating a task's pull requests forgets its shared answer.")
        try assert(probes() == 3, "The forgotten answer is asked again")
        try setPullRequest("pending")
        try assert((try runCLI(["task", "pr", "autopilot", taskID], extraEnvironment: cacheEnvironment)["result"] as? [String: Any])?["action"] as? String == "pending", "A pass with pending checks is pending")
        try FileManager.default.removeItem(at: stateURL)
        let failed = try runCLI(["task", "pr", "status", taskID, "--shared"], expectedStatus: 1, extraEnvironment: cacheEnvironment)
        try assert((failed["error"] as? [String: Any])?["code"] as? String == "operation_failed", "A failed probe is operation_failed")
        try setPullRequest("pending")
        try assert(try health(["--shared"]) == "pending", "A pass forgets the shared answer, and a failed probe isn't kept.")
        try assert(try diagnosticEvents().contains { $0["event"] as? String == "task.pr.status.shared" && $0["taskID"] as? String == taskID }, "The reused answers are recorded.")
        try Data().write(to: callLogURL, options: .atomic)

        // Pending checks: the PR number turns blue, and no fix turn is sent.
        try launchApp(defaultParent: fixture.parent.path, environmentOverrides: ghEnvironment)
        let prLinkID = "task-pr-link-\(taskID)-801"
        func prLinkValue() -> String? { (try? query(prLinkID))??.value }
        _ = try waitFor(prLinkID, timeout: .seconds(10))
        _ = try waitFor(prLinkID, timeout: .seconds(15)) { $0.value == "pending" }
        try assert(!((try? String(contentsOf: callLogURL, encoding: .utf8))?.contains("threads 801") ?? false), "A PR-mode card's probe leaves review threads alone.")
        let modePill = try waitFor("task-pr-mode-\(taskID)", timeout: .seconds(5))
        try assert(modePill.value == "pr", "The pill shows the task's own chosen mode.")
        try assert(modePill.height >= 30, "The pill keeps a comfortable hit target: \(modePill.bounds)")
        try attach("Pending checks colour the PR number blue")
        try attach("Pending checks colour the PR number blue (card)", elementID: "task-card-\(taskID)")

        // A rerun counts only by its latest run, as on GitHub.
        for (checks, state, failing) in [("rerun-success", "success", [String]()), ("rerun-failure", "failure", ["fixture-ci"]), ("workflows", "failure", ["build"]), ("workflows-failing", "failure", ["build"]), ("statuses", "success", [String]()), ("untimed", "success", [String]())] {
            try setPullRequest(checks)
            let rerunStatus = try unwrap(try runCLI(["task", "pr", "status", taskID], extraEnvironment: ghEnvironment)["result"] as? [[String: Any]], "the status")
            try assert(rerunStatus.first?["checks"] as? String == state, "\(checks): \(rerunStatus)")
            try assert(rerunStatus.first?["failingChecks"] as? [String] == failing, "\(checks): \(rerunStatus)")
        }
        try setPullRequest("failure", threads: 1)
        let withThreads = try unwrap(try runCLI(["task", "pr", "status", taskID, "--review-threads"], extraEnvironment: ghEnvironment)["result"] as? [[String: Any]], "the status with threads")
        try assert(withThreads.first?["unresolvedReviewThreads"] as? Int == 1, "--review-threads reads them.")
        try Data().write(to: callLogURL, options: .atomic)
        try setPullRequest("pending")

        // Autopilot on while checks run: no fix turn, only the slow poll.
        try selectPullRequestMode("autopilot", taskID: taskID)
        try waitUntil(timeout: .seconds(5), "Turning autopilot on should persist in the plugin's state.") { (try? self.pullRequestMode(taskID: taskID)) == "autopilot" }
        try waitUntil(timeout: .seconds(15), "Autopilot reads the PR's review threads.") { (try? String(contentsOf: callLogURL, encoding: .utf8))?.contains("threads 801") ?? false }
        try Data(Self.linuxFixtureHoldSeconds.utf8).write(to: holdRelease, options: .atomic)
        try assert(staysFalse(for: 5) { FileManager.default.fileExists(atPath: turnActive.path) }, "Pending checks must not start a fix turn.")
        try assert(try taskRecord(id: taskID)?["status"] as? String == "Review", "The task stays in Review")
        try assert(!(try lastUserMessage().hasPrefix("Playhouse autopilot:")), "No autopilot prompt was sent")
        // The plugin's service did this itself, on the mode change and then on its slow poll.
        func follows(_ trigger: String) -> Int {
            ((try? diagnosticEvents()) ?? []).filter {
                $0["event"] as? String == "plugin.pull_request_mode.follow" && $0["taskID"] as? String == taskID && $0["trigger"] as? String == trigger
            }.count
        }
        try assert(follows("mode") >= 1, "Choosing Green in Review makes the plugin follow the task.")
        try waitUntil(timeout: .seconds(15), "Running checks are followed on the slow poll.") { follows("poll") >= 1 }
        // Each pass records its result: with checks still running, the poll's pass is pending.
        try waitUntil(timeout: .seconds(15), "The poll's pass records that the checks are still pending.") {
            ((try? self.diagnosticEvents()) ?? []).contains {
                $0["event"] as? String == "plugin.pull_request_mode.followed" && $0["taskID"] as? String == taskID
                    && $0["trigger"] as? String == "poll" && $0["action"] as? String == "pending"
            }
        }

        // Red: failing checks and unresolved threads, found by the poll, make autopilot send a fix turn.
        try setPullRequest("failure", threads: 2)
        try driveAutopilotFixTurn(outcome: "completed") {
            try waitUntil(timeout: .seconds(10), "A fix turn brings the task back to In Progress.") { (try? self.taskRecord(id: taskID)?["status"] as? String) == "In Progress" }
            try waitUntil(timeout: .seconds(10), "Failing checks should colour the PR number red.") { prLinkValue() == "red" }
            let prompt = try lastUserMessage()
            try assert(prompt.hasPrefix("Playhouse autopilot:"), prompt)
            for expected in ["#801", "failing checks: fixture-ci", "2 unresolved review threads", "critically", "reply", "resolve",
                             "keeps the pull request red until it is resolved on GitHub", "waiting-response", "Jira"] {
                try assert(prompt.contains(expected), "The fix prompt should mention \(expected): \(prompt)")
            }
            try attach("Autopilot moved the red PR's task back to In Progress with a fix turn")
            try attach("Failing checks colour the PR number red (card)", elementID: "task-card-\(taskID)")
            // The fix is pushed: the threads are answered and resolved, and CI reruns.
            try setPullRequest("pending")
        }
        try assertTaskVisible("PR autopilot UI", inColumn: "Review")
        try waitUntil(timeout: .seconds(20), "Rerunning checks after the fix should show blue.") { prLinkValue() == "pending" }
        // CI passes; the plugin's slow poll, not a focus change, notices: its pass reads the
        // review threads, finds the PR green and resets the loop guard.
        let threadReads = { (try? String(contentsOf: callLogURL, encoding: .utf8))?.components(separatedBy: "\n").filter { $0 == "threads 801" }.count ?? 0 }
        let readsBeforeGreen = threadReads()
        try setPullRequest("success")
        try waitUntil(timeout: .seconds(20), "Passing checks should colour the PR number green.") { prLinkValue() == "green" }
        let fixPromptCount = { () throws -> Int in
            try self.unwrap((try self.runCLI(["conversation", "history", taskID])["result"] as? [String: Any])?["messages"] as? [[String: Any]], "messages")
                .filter { ($0["text"] as? String)?.hasPrefix("Playhouse autopilot:") == true }.count
        }
        let fixPrompts = try fixPromptCount()
        try attach("Autopilot fixed the PR and its number turned green")
        try attach("The PR number turned green (card)", elementID: "task-card-\(taskID)")

        // The same red state as the first fix returns after green; the focus probe picks it
        // up, green reset the loop guard so it is fixed again, and the model stops the loop.
        try waitUntil(timeout: .seconds(15), "Green should run the plugin's pass that resets the loop guard.") { threadReads() >= readsBeforeGreen + 1 }
        try setPullRequest("failure", threads: 2)
        let focusFollows = follows("focus")
        try activateOtherAppThenReturn()
        try waitUntil(timeout: .seconds(15), "Coming back to the app makes the plugin follow its Green task in Review.") { follows("focus") > focusFollows }
        try driveAutopilotFixTurn(outcome: "waiting-response") {
            try assert(try lastUserMessage().hasPrefix("Playhouse autopilot:"), "The red-again state sends a fix turn")
        }
        try FileManager.default.removeItem(at: holdRelease)
        try assertTaskVisible("PR autopilot UI", inColumn: "Waiting Response")
        try assert(try fixPromptCount() == fixPrompts + 1, "A green PR needs no fix turn; only the red-again state sends one.")
        try attach("A fix turn that reports waiting-response stops the autopilot loop")

        // The user sends the task back to Review: autopilot tries the still-red PR once
        // more, and when that fix changes nothing it stops with a reason.
        try openTask(named: "PR autopilot UI")
        _ = try assertAutomaticMessageBubble(taskID: taskID, containing: "Playhouse autopilot:")
        try attach("Autopilot fix prompt shown as an automatic Playhouse message")
        // The task passes through Review only until the board runs autopilot again, so the
        // fix-turn wait below, not this status, proves autopilot picked it back up.
        try completeCurrentTaskWithFixtureAnswers(taskTitle: "PR autopilot UI", expectedFinalStatus: "In Progress", whileTurnHeld: {
            try Data(Self.linuxFixtureHoldSeconds.utf8).write(to: holdRelease, options: .atomic)
        })
        try click(waitFor("back-to-board-button"))
        try waitUntil(timeout: .seconds(15), "Reaching Review makes the plugin follow its Green task.") { follows("review") >= 1 }
        try driveAutopilotFixTurn(outcome: "completed") {}
        try FileManager.default.removeItem(at: holdRelease)
        try waitUntil(timeout: .seconds(30), "An unchanged red state should stop autopilot in Waiting Response.") {
            (try? self.taskRecord(id: taskID)?["status"] as? String) == "Waiting Response"
        }
        let reason = try taskRecord(id: taskID)?["statusMessage"] as? String
        try assert((reason ?? "").contains("nothing changed"), reason ?? "nil")
        try assert(try fixPromptCount() == fixPrompts + 2, "One more fix prompt was sent")
        try assertTaskVisible("PR autopilot UI", inColumn: "Waiting Response")
        try attach("Autopilot stops with a reason when nothing changed since its last fix")
        try attach("Autopilot stops with a reason (card)", elementID: "task-card-\(taskID)")

        // A pass the plugin started asks it again before it merges: with the mode no longer
        // Merge, it merges nothing.
        try setPullRequest("success")
        try assert((try runCLI(["task", "move", taskID, "Review"], extraEnvironment: ghEnvironment)["result"] as? [String: Any])?["status"] as? String == "Review", "The task moves to Review")
        // The move to Review starts the plugin's own pass; until it lets go of the task, a
        // second pass skips it without asking the plugin, so ask again until one is declined.
        try waitUntil(timeout: .seconds(20), "The plugin declined the merge for a Green task.") {
            let declined = (try? self.runCLI(["task", "pr", "autopilot", taskID, "--merge", "--confirm-with", "pull-request-mode"], extraEnvironment: ghEnvironment))?["result"] as? [String: Any]
            try self.assert(declined?["action"] as? String == "inactive", "A Green task's merge pass merges nothing: \(String(describing: declined))")
            return ((try? self.diagnosticEvents()) ?? []).contains {
                $0["event"] as? String == "plugin.pull_request_mode.declined" && $0["taskID"] as? String == taskID && $0["action"] as? String == "merge"
            }
        }
        _ = try waitFor(prLinkID, timeout: .seconds(10))
        try assert(staysFalse(for: 3) { prLinkValue() == "merged" }, "The declined pass merged nothing.")
        let missingPlugin = try runCLI(["task", "pr", "autopilot", taskID, "--confirm-with"], expectedStatus: 2)
        try assert((missingPlugin["error"] as? [String: Any])?["code"] as? String == "invalid_argument", "--confirm-with needs a plugin id")
        try assertTaskVisible("PR autopilot UI", inColumn: "Review")
        try attach("A Green task's merge pass merges nothing (card)", elementID: "task-card-\(taskID)")
    }
    // case-contract: test_green_mode_fixes_pull_request_conflicts_with_custom_prompts | Green mode fixes a pull request's merge conflicts, so the task card needs no separate conflict action: an autopilot pass for a task in Review whose linked pull request conflicts with its base branch, with passing checks and one unresolved review thread, sends one visible Playhouse autopilot fix turn through the task's provider that names the merge conflicts and the thread, carries the Green prompt's guidance, states that an unresolved review thread keeps the pull request red until it is resolved on GitHub even when the Green prompt is changed, tells the agent to merge the pull request's base branch into the task branch and resolve the conflicts by the Merge conflict resolution prompt, and keeps Playhouse's commit and waiting-response rules after them. With both prompts changed in Settings, the turn carries the changed guidance instead of the defaults. The task is In Progress during the turn and returns to Review when it reports completed, and a red pull request without conflicts or review threads gets no merge conflict or review thread instructions. In the window, the conflicting pull request's number shows red with no conflict action beside it, choosing Green for the task sends that fix turn, and the conversation shows it as an automatic Playhouse message.
    func test_green_mode_fixes_pull_request_conflicts_with_custom_prompts() throws {
        let executable = try makeCodexFixture(emptyQuestions: false)
        codexFixtureExecutable = executable.path
        var ghEnvironment = try makeGitHubStateFixture(expectedNumbers: []).merging(Self.prCheckCooldownEnvironment) { $1 }
        ghEnvironment["PLAYHOUSE_E2E_PR_AUTOPILOT_POLL_SECONDS"] = "2"
        let stateURL = URL(fileURLWithPath: try unwrap(ghEnvironment["PLAYHOUSE_E2E_GH_STATE_PATH"]))
        func setPullRequest(_ state: String) throws {
            try state.write(to: stateURL, atomically: true, encoding: .utf8)
        }
        let holdRelease = URL(fileURLWithPath: executable.path + ".hold-release")
        let turnActive = URL(fileURLWithPath: executable.path + ".turn-active")
        let turnRelease = URL(fileURLWithPath: executable.path + ".turn-release")
        defer {
            try? "Release the fixture turn.\n".write(to: turnRelease, atomically: true, encoding: .utf8)
            try? FileManager.default.removeItem(at: holdRelease)
        }
        try setPullRequest("803=conflicting\n803.checks=success\n803.threads=1\n")

        try launchApp(defaultParent: fixture.parent.path, environmentOverrides: ghEnvironment)
        let created = try unwrap(try runCLI([
            "task", "create", "--title", "Green conflicts UI", "--repo", fixture.primary.path,
            "--merge-target", "\(fixture.primary.path)=main", "--prompt", Self.fixtureTaskPrompt,
        ])["result"] as? [String: Any], "the created task")
        let taskID = try unwrap(created["id"] as? String, "the task id")
        try openTask(named: "Green conflicts UI")
        try completeCurrentTaskWithFixtureAnswers(taskTitle: "Green conflicts UI")
        try click(waitFor("back-to-board-button"))
        _ = try waitFor("task-card-\(taskID)", timeout: .seconds(10))
        terminateApp()
        try seedTaskPullRequest(taskID: taskID, number: 803, url: "https://github.com/playhouse-test/fixture/pull/803")
        let greenGuidance = "Fix only what the failing checks and conflicts require, and keep each commit small."
        let conflictGuidance = "When both sides changed the same lines, keep the base branch's behavior and reapply the task's change on top."
        _ = try runCLI(["settings", "set-prompt", "green", "--text", greenGuidance])
        _ = try runCLI(["settings", "set-prompt", "merge-conflicts", "--text", conflictGuidance])
        func lastUserMessage() throws -> String {
            let history = try unwrap(try runCLI(["conversation", "history", taskID])["result"] as? [String: Any], "the history")
            let messages = try unwrap(history["messages"] as? [[String: Any]], "the messages")
            return try unwrap(messages.last(where: { $0["role"] as? String == "user" })?["text"] as? String, "the last user message")
        }
        /// Holds the next fix turn, checks its prompt while it runs, then reports completed.
        func driveFixTurn(whileHeld: (String) throws -> Void) throws {
            try waitUntil(timeout: .seconds(20), "Green should send a fix turn for the red pull request.") { FileManager.default.fileExists(atPath: turnActive.path) }
            try waitUntil(timeout: .seconds(10), "A fix turn brings the task back to In Progress.") { (try? self.taskRecord(id: taskID)?["status"] as? String) == "In Progress" }
            let prompt = try lastUserMessage()
            try assert(prompt.hasPrefix("Playhouse autopilot:"), prompt)
            try whileHeld(prompt)
            _ = try runCLI(["task", "outcome", taskID, "completed"])
            try "Release the fixture turn.\n".write(to: turnRelease, atomically: true, encoding: .utf8)
            try waitUntil(timeout: .seconds(10), "The fix turn ends") { !FileManager.default.fileExists(atPath: turnActive.path) }
            try waitUntil(timeout: .seconds(20), "Reporting completed returns the task to Review.") { (try? self.taskRecord(id: taskID)?["status"] as? String) == "Review" }
        }

        // The conflicting pull request shows red, with no separate conflict action.
        try launchApp(defaultParent: fixture.parent.path, environmentOverrides: ghEnvironment)
        let prLinkID = "task-pr-link-\(taskID)-803"
        _ = try waitFor(prLinkID, timeout: .seconds(10))
        _ = try waitFor(prLinkID, timeout: .seconds(15)) { $0.value == "red" }
        try assert(try queryAll("task-resolve-pr-conflicts-*").isEmpty, "The task card offers no separate conflict action; Green fixes conflicts.")
        try attach("A conflicting PR shows red with no conflict action (card)", elementID: "task-card-\(taskID)")

        // Choosing Green sends the fix turn with the conflict steps and the changed prompts.
        try Data(Self.linuxFixtureHoldSeconds.utf8).write(to: holdRelease, options: .atomic)
        try selectPullRequestMode("autopilot", taskID: taskID)
        try driveFixTurn { prompt in
            for expected in ["#803", "merge conflicts with its base branch", "1 unresolved review thread", greenGuidance,
                             "keeps the pull request red until it is resolved on GitHub",
                             "Merge conflicts: merge the pull request's base branch into the task branch", conflictGuidance,
                             "Playhouse pushes the task branch when you report `completed`", "waiting-response"] {
                try assert(prompt.contains(expected), "The fix prompt should carry \(expected): \(prompt)")
            }
            let green = try unwrap(prompt.range(of: greenGuidance)), conflicts = try unwrap(prompt.range(of: conflictGuidance))
            let rules = try unwrap(prompt.range(of: "waiting-response"))
            try assert(green.lowerBound < conflicts.lowerBound && conflicts.lowerBound < rules.lowerBound, "Green guidance, then the conflict steps, then Playhouse's rules.")
            try assert(!prompt.contains("critically"), "A changed Green prompt replaces the default guidance.")
            try assert(!prompt.contains("Preserve the intended changes from both sides"), "A changed conflict prompt replaces the default guidance.")
            try attach("Green sent a fix turn for the conflicting PR")
            // The agent merges the base branch, resolves the conflicts and pushes; CI reruns.
            try setPullRequest("803=unmerged\n803.checks=pending\n")
        }

        // Failing checks without conflicts, with the default prompts: no conflict steps.
        _ = try runCLI(["settings", "reset-prompt", "green"])
        _ = try runCLI(["settings", "reset-prompt", "merge-conflicts"])
        try waitUntil(timeout: .seconds(20), "Rerunning checks after the fix show blue.") { (try? self.query(prLinkID))??.value == "pending" }
        try attach("After the fix turn the card shows the rerunning checks in blue")
        try attach("After the fix turn the card shows the rerunning checks in blue (card)", elementID: "task-card-\(taskID)")
        try setPullRequest("803=unmerged\n803.checks=failure\n803.threads=0\n")
        try driveFixTurn { prompt in
            try assert(prompt.contains("failing checks: fixture-ci"), prompt)
            try assert(prompt.contains("critically"), "The default Green guidance is back: \(prompt)")
            try assert(!prompt.contains("Merge conflicts:"), "A pull request without conflicts gets no conflict steps: \(prompt)")
            try assert(!prompt.contains("Review threads:"), "A pull request without review threads gets no review thread line: \(prompt)")
            try setPullRequest("803=unmerged\n803.checks=pending\n")
        }
        try FileManager.default.removeItem(at: holdRelease)

        try openTask(named: "Green conflicts UI")
        let bubble = try assertAutomaticMessageBubble(taskID: taskID, containing: "Merge conflicts:")
        try attach("Green's conflict fix turn shown as an automatic Playhouse message", elementID: bubble.id ?? "")
    }
    // case-contract: test_task_pr_merge_mode_merges_green_pull_request | Merge mode (a `task pr autopilot --merge` pass, which the pull-request-mode plugin runs for its Merge tasks) does everything autopilot does (it reads review threads, and red pull requests take the same autopilot fix path covered by the autopilot case) and also merges each linked pull request once it is green: with checks still running, or no checks reported yet on a freshly pushed head, it merges nothing and the task stays in Review; once checks pass (or the head has had no checks past the registration grace, as in a repository without CI) with no unresolved threads and GitHub reporting it mergeable, it merges the PR through GitHub CLI, pinned to the head commit it saw green, with the first merge method the repository allows (squash when allowed, otherwise a merge commit), exactly once; the PR reads as merged, the task stays in Review for the user to complete, and the card shows the merged completion action. A head that still has no checks after the registration grace is merged all the same. A merge GitHub refuses (for example a required review) moves the task to Waiting Response with GitHub's reason instead of retrying. Independent event monitors match direct and externally confirmed merges by task and target branch, once per PR across repeated status refreshes. A plugin service receives the same merge payload, and the mounted task card plugin hears only the event for its own task. The merged checkmark then moves the task to Done on the merge its card shows, without asking GitHub again, while an ordinary move asks and is refused when GitHub answers that the pull request is unmerged.
    func test_task_pr_merge_mode_merges_green_pull_request() throws {
        let source = #"""
Playhouse.service.on("task.pullRequestMerged", function (event) {
  return Playhouse.setState(event.taskID, event.payload);
});
function MergeLabel() {
  var props = Playhouse.useProps();
  var count = React.useState(0);
  React.useEffect(function () {
    return Playhouse.on("task.pullRequestMerged", function () {
      count[1](function (n) { return n + 1; });
    });
  }, []);
  return h(Text, { testID: "merge-count-" + props.task.id }, "Merge events: " + count[0]);
}
Playhouse.render(h(MergeLabel));
"""#
        try writeInstalledPlugin("merge-observer", source: source, placement: "taskItem", presentation: "inline",
                                 extra: ["events": ["task.pullRequestMerged"]])
        codexFixtureExecutable = try makeCodexFixture(emptyQuestions: false).path
        var ghEnvironment = try makeGitHubStateFixture(expectedNumbers: []).merging(Self.prCheckCooldownEnvironment) { $1 }
        ghEnvironment["PLAYHOUSE_E2E_PR_AUTOPILOT_POLL_SECONDS"] = "2"
        let stateURL = URL(fileURLWithPath: try unwrap(ghEnvironment["PLAYHOUSE_E2E_GH_STATE_PATH"]))
        let callLogURL = URL(fileURLWithPath: try unwrap(ghEnvironment["PLAYHOUSE_E2E_GH_CALL_LOG"]))
        let mergeLogURL = URL(fileURLWithPath: try unwrap(ghEnvironment["PLAYHOUSE_E2E_GH_CREATE_LOG"]))
        func merges() -> [String] {
            ((try? String(contentsOf: mergeLogURL, encoding: .utf8)) ?? "").components(separatedBy: "\n").filter { $0.hasPrefix("merge") }
        }
        try "811=unmerged\n811.checks=pending\n812=unmerged\n812.checks=none\n812.merge=Pull request is not mergeable: a review is required\n"
            .write(to: stateURL, atomically: true, encoding: .utf8)

        try launchApp(defaultParent: fixture.parent.path, environmentOverrides: ghEnvironment)
        var taskIDs: [String] = []
        for (title, repository) in [("PR merge mode UI", fixture.primary), ("PR merge refused UI", fixture.secondary)] {
            let created = try unwrap(try runCLI([
                "task", "create", "--title", title, "--repo", repository.path, "--merge-target", "\(repository.path)=main",
                "--prompt", Self.fixtureTaskPrompt,
            ])["result"] as? [String: Any], "the created task")
            taskIDs.append(try unwrap(created["id"] as? String, "the task id"))
            try openTask(named: title)
            try completeCurrentTaskWithFixtureAnswers(taskTitle: title)
            try click(waitFor("back-to-board-button"))
        }
        let (taskID, refusedID) = (taskIDs[0], taskIDs[1])
        func watchMerge(_ id: String, branch: String, name: String) throws -> String {
            let config = try monitorConfig(name: name, eventTrigger: [
                "name": "task.pullRequestMerged", "fields": ["taskID": id, "targetBranch": branch]
            ])
            return try createMonitor(config)
        }
        let direct = try watchMerge(taskID, branch: "main", name: "Direct merge")
        let external = try watchMerge(refusedID, branch: "main", name: "External merge")
        let unrelated = try watchMerge(taskID, branch: "elsewhere", name: "Unrelated branch")
        /// The no-checks grace runs from the head's commit time; pin it either way.
        func commitHead(_ id: String, committedAt: String? = nil) throws {
            let record = try unwrap((try taskRecord(id: id)?["repositoryWorktrees"] as? [[String: Any]])?.first, "the repository")
            let worktree = URL(fileURLWithPath: try unwrap(record["worktreePath"] as? String, "the worktree"), isDirectory: true)
            let dates = committedAt.map { ["GIT_AUTHOR_DATE": $0, "GIT_COMMITTER_DATE": $0] } ?? [:]
            _ = try runGitOutput(worktree, ["commit", "--allow-empty", "-m", "Fixture head"], environment: dates)
        }
        terminateApp()
        try seedTaskPullRequest(taskID: taskID, number: 811, url: "https://github.com/playhouse-test/fixture/pull/811")
        try seedTaskPullRequest(taskID: refusedID, number: 812, url: "https://github.com/playhouse-test/fixture/pull/812")
        try launchApp(defaultParent: fixture.parent.path, environmentOverrides: ghEnvironment)

        let prLinkID = "task-pr-link-\(taskID)-811"
        _ = try waitFor(prLinkID, timeout: .seconds(10))
        _ = try waitFor(prLinkID, timeout: .seconds(15)) { $0.value == "pending" }
        let pillID = "task-pr-mode-\(taskID)"
        try click(waitFor(pillID, timeout: .seconds(5)))
        let mergeOption = try settledPillOption("merge", taskID: taskID)
        try attach("The open mode pill offers Merge beside the linked PR")
        try attach("The open pill beside the linked PR (card)", elementID: "task-card-\(taskID)")
        try click(mergeOption)
        _ = try waitFor(pillID, timeout: .seconds(5)) { $0.value == "merge" }
        try waitUntil(timeout: .seconds(5), "Merge is saved") { (try? self.pullRequestMode(taskID: taskID)) == "merge" }
        try waitUntil(timeout: .seconds(15), "Merge mode reads review threads like autopilot.") { (try? String(contentsOf: callLogURL, encoding: .utf8))?.contains("threads 811") ?? false }
        try assert(staysFalse(for: 5) { !merges().isEmpty }, "Running checks must not be merged.")
        try commitHead(taskID)
        try (try String(contentsOf: stateURL, encoding: .utf8)).replacingOccurrences(of: "811.checks=pending", with: "811.checks=none")
            .write(to: stateURL, atomically: true, encoding: .utf8)
        try assert(staysFalse(for: 5) { !merges().isEmpty }, "A head with no checks reported yet must not be merged.")
        try assert(try taskRecord(id: taskID)?["status"] as? String == "Review", "A freshly pushed head may not have registered its checks yet.")
        try (try String(contentsOf: stateURL, encoding: .utf8)).replacingOccurrences(of: "811.checks=none", with: "811.checks=pending")
            .write(to: stateURL, atomically: true, encoding: .utf8)
        try attach("Merge mode waits while checks run")

        try (try String(contentsOf: stateURL, encoding: .utf8)).replacingOccurrences(of: "811.checks=pending", with: "811.checks=success")
            .write(to: stateURL, atomically: true, encoding: .utf8)
        _ = try waitFor("task-complete-merged-pr-\(taskID)", timeout: .seconds(20))
        try assert(merges().filter { $0.contains("\t811\t") } == ["merged\t811\t--squash"], "The PR is merged once with the first allowed method: \(merges())")
        try assert(try taskRecord(id: taskID)?["status"] as? String == "Review", "Merging leaves the task in Review for the user to complete.")
        _ = try waitFor("merge-count-\(taskID)") { $0.label == "Merge events: 1" }
        _ = try waitFor("merge-count-\(refusedID)") { $0.label == "Merge events: 0" }
        try attach("Merge mode merged the green PR and the card offers completion")

        // Long past the grace with still no checks (a repository without CI): merge mode
        // still attempts the merge; GitHub refuses it, so the task stops with GitHub's reason.
        try commitHead(refusedID, committedAt: "2020-01-01T00:00:00Z")
        try selectPullRequestMode("merge", taskID: refusedID)
        try waitUntil(timeout: .seconds(20), "A refused merge of a PR with no checks should stop merge mode in Waiting Response.") {
            (try? self.taskRecord(id: refusedID)?["status"] as? String) == "Waiting Response"
        }
        let noCIReason = try taskRecord(id: refusedID)?["statusMessage"] as? String ?? ""
        try assert(noCIReason.contains("couldn't merge pull request #812") && !noCIReason.contains("no checks"), noCIReason)
        try assert(merges().filter { $0.contains("\t812\t") } == ["merge-failed\t812\t--squash"], "No checks past the grace is still merged, with the first allowed method: \(merges())")
        try assertTaskVisible("PR merge refused UI", inColumn: "Waiting Response")
        try attach("Merge mode attempts the merge when GitHub reports no checks")

        // The user sends it back to Review; GitHub still refuses the merge. The
        // `repo.methods` line, written after #811 merged, disallows squash from here on.
        try (try String(contentsOf: stateURL, encoding: .utf8))
            .appending("repo.methods=merge,rebase\n").write(to: stateURL, atomically: true, encoding: .utf8)
        try openTask(named: "PR merge refused UI")
        // Settling covers Review, the probe, the daemon's merge attempt, and its refusal.
        try completeCurrentTaskWithFixtureAnswers(taskTitle: "PR merge refused UI", expectedFinalStatus: "Waiting Response", settleTimeout: .seconds(30))
        try click(waitFor("back-to-board-button"))
        try waitUntil(timeout: .seconds(20), "A refused merge should stop in Waiting Response.") {
            ((try? self.taskRecord(id: refusedID)?["statusMessage"] as? String) ?? "").contains("couldn't merge pull request #812")
        }
        let reason = try taskRecord(id: refusedID)?["statusMessage"] as? String ?? ""
        try assert(reason.contains("couldn't merge pull request #812") && reason.contains("a review is required"), reason)
        try assertTaskVisible("PR merge refused UI", inColumn: "Waiting Response")
        try assert(merges().filter { $0.contains("\t812\t") } == ["merge-failed\t812\t--squash", "merge-failed\t812\t--merge"], "A refused merge is not retried within a pass: \(merges())")
        try attach("A refused merge stops in Waiting Response with GitHub's reason")
        try assert(cli(["monitor", "get", external])["lastRun"] == nil, "A refused merge leaves the monitor idle")
        try assert(pluginState("merge-observer")[refusedID] == nil, "A refused merge emits no plugin event")
        try (try String(contentsOf: stateURL, encoding: .utf8)).replacingOccurrences(of: "812=unmerged", with: "812=merged")
            .write(to: stateURL, atomically: true, encoding: .utf8)
        for _ in 0..<2 {
            _ = try runCLI(["task", "pr", "status", refusedID], extraEnvironment: ghEnvironment)
        }
        _ = try waitFor("merge-count-\(refusedID)") { $0.label == "Merge events: 1" }
        try waitUntil(timeout: .seconds(10), "Both confirmed events reach the plugin service") {
            let state = try self.pluginState("merge-observer")
            return [taskID, refusedID].allSatisfy { (state[$0] as? [String: Any])?["targetBranch"] as? String == "main" }
        }

        // The merged checkmark completes the task on the merge its card shows: GitHub's answer changes
        // first, so a move that asked again would be refused.
        let mergedRecord = try unwrap((try taskRecord(id: taskID)?["repositoryWorktrees"] as? [[String: Any]])?.first, "the merged repository")
        let mergedWorktree = URL(fileURLWithPath: try unwrap(mergedRecord["worktreePath"] as? String, "the merged worktree"), isDirectory: true)
        let hasUncommittedChanges = !(try runGitOutput(mergedWorktree, "status", "--porcelain")).isEmpty
        try (try String(contentsOf: stateURL, encoding: .utf8)).replacingOccurrences(of: "811=merged", with: "811=unmerged")
            .write(to: stateURL, atomically: true, encoding: .utf8)
        try click(waitFor("task-complete-merged-pr-\(taskID)"))
        if hasUncommittedChanges { try click(waitFor("discard-changes-confirm-button", timeout: .seconds(10))) }
        try waitUntil(timeout: .seconds(15), "Completing the merged pull request moves the task to Done without asking GitHub again.") {
            (try? self.taskRecord(id: taskID)?["status"] as? String) == "Done"
        }
        try waitForAbsence("task-complete-merged-pr-\(taskID)", timeout: .seconds(10))
        try attach("The merged checkmark moved the task to Done")
        try monitorsPopover()
        for monitor in [direct, external] {
            _ = try waitFor("monitor-unread-\(monitor)", containing: "1")
            try assert(monitorHistory(monitor) == ["Poll action ran"], "Each merge reaches its subscriber once")
        }
        _ = try waitFor("monitor-status-\(unrelated)", containing: "Never run")
        try attach("Direct and externally confirmed merges reached their monitors")
    }

    // case-contract: test_task_pr_conflicts_detect_without_mutation | The real Git CLI detects merge conflicts without mutation, and PR creation still publishes the task branch and reaches the normal GitHub CLI path; conflicts do not block PR creation. PR creation writes its description with the task's provider, sending the Pull request description prompt, changed in Settings here, followed by the task title and the conversation. CLI/XPC resolves staged conflicts locally without pushing and commits and pushes a staged resolution without changing the target. The paired UI confirms PR creation proceeds for a conflicted branch, and once the conflicting PR is linked its number shows red with no separate conflict action beside it.
    func test_task_pr_conflicts_detect_without_mutation() throws {
        codexFixtureExecutable = try makeCodexFixture(emptyQuestions: false).path
        // The fixture gh fails the first create, so the click reaches the normal GitHub CLI
        // failure without depending on an installed gh or its sign-in.
        let ghEnvironment = try makeGitHubStateFixture(expectedNumbers: [])
        try "1".write(to: URL(fileURLWithPath: try unwrap(ghEnvironment["PLAYHOUSE_E2E_GH_CREATE_FAILURE_PATH"])), atomically: true, encoding: .utf8)
        try launchApp(defaultParent: fixture.parent.path, environmentOverrides: ghEnvironment.merging(Self.prCheckCooldownEnvironment) { $1 })
        let created = try unwrap(try runCLI([
            "task", "create", "--title", "PR conflict choice UI", "--prompt", Self.fixtureTaskPrompt, "--repo", fixture.primary.path,
            "--merge-target", "\(fixture.primary.path)=main",
        ])["result"] as? [String: Any], "the created task")
        let taskID = try unwrap(created["id"] as? String, "the task id")
        // Manual, the default, kept explicit: this case drives the manual PR path.
        try setPullRequestMode("manual", taskID: taskID)
        _ = try unwrap((created["repositoryWorktrees"] as? [[String: Any]])?.first, "the repository")
        try openTask(named: "PR conflict choice UI")
        try completeCurrentTaskWithFixtureAnswers(taskTitle: "PR conflict choice UI")
        let completedRecord = try unwrap((try taskRecord(id: taskID)?["repositoryWorktrees"] as? [[String: Any]])?.first, "the started repository")
        let worktree = URL(fileURLWithPath: try unwrap(completedRecord["worktreePath"] as? String, "the worktree"), isDirectory: true)

        let conflictPath = "playhouse-pr-conflict-fixture.txt"
        try "target branch version\n".write(to: fixture.primary.appendingPathComponent(conflictPath), atomically: true, encoding: .utf8)
        try runGit(fixture.primary, "add", conflictPath)
        try runGit(fixture.primary, "commit", "-m", "Update PR target fixture")
        try "task branch version\n".write(to: worktree.appendingPathComponent(conflictPath), atomically: true, encoding: .utf8)
        try runGit(worktree, "add", conflictPath)
        try runGit(worktree, "commit", "-m", "Update task branch fixture")
        let branchHead = try runGitOutput(worktree, "rev-parse", "HEAD")
        let targetHead = try runGitOutput(fixture.primary, "rev-parse", "main")
        let remote = runDirectory.appendingPathComponent("pr-conflict-origin.git", isDirectory: true)
        try assert(!FileManager.default.fileExists(atPath: remote.path), "Each UI case should start with an isolated bare remote fixture.")
        try FileManager.default.createDirectory(at: remote, withIntermediateDirectories: true)
        _ = try runGitOutput(remote, "init", "--bare")
        try runGit(fixture.primary, "remote", "add", "origin", remote.path)
        try runGit(fixture.primary, "push", "--set-upstream", "origin", "main")
        let conflictResult = try runCLI(["task", "pr", "conflicts", taskID])["result"] as? [String: Any]
        try assert(conflictResult?["repositories"] as? [String] == [fixture.primary.path], "The conflict is detected: \(String(describing: conflictResult))")
        try assert(try runGitOutput(worktree, "rev-parse", "HEAD") == branchHead, "Conflict detection must leave the task branch unchanged.")
        try assert(try runGitOutput(fixture.primary, "rev-parse", "main") == targetHead, "Conflict detection must leave the target branch unchanged.")
        try assert(try String(contentsOf: worktree.appendingPathComponent(conflictPath), encoding: .utf8) == "task branch version\n", "The task file is unchanged")
        try assert(try String(contentsOf: fixture.primary.appendingPathComponent(conflictPath), encoding: .utf8) == "target branch version\n", "The target file is unchanged")

        // PR creation writes its description with the changed Pull request description prompt.
        let descriptionPrompt = "Write a very concise GitHub pull request description. Format it as a changelog with Added, Changed and Fixed sections."
        _ = try runCLI(["settings", "set-prompt", "pr-description", "--text", descriptionPrompt])

        try click(waitFor("back-to-board-button"))
        let prButtonID = "task-create-pr-\(taskID)"
        _ = try waitFor(prButtonID, timeout: .seconds(5))
        try click(revealOnBoard(prButtonID))
        let message = try waitForAlert(title: "Pull request operation failed", timeout: .seconds(10))
        try assert(!message.hasPrefix("Resolve conflicts"), "Conflicts must no longer block PR creation: \(message)")
        try assert(message.contains("GitHub CLI couldn't complete the request. fixture GitHub create failure"),
                   "The failure should come from the normal GitHub CLI create call, not a conflict preflight: \(message)")
        try dismissAlert("OK")
        let createCalls = try String(contentsOfFile: try unwrap(ghEnvironment["PLAYHOUSE_E2E_GH_CREATE_LOG"]), encoding: .utf8)
        let failedCreateDirectories = createCalls.components(separatedBy: "\n").filter { $0.hasPrefix("failed\t") }
            .compactMap { $0.split(separator: "\t", maxSplits: 2).dropFirst().first.map(String.init) }
        try assert(failedCreateDirectories == [worktree.resolvingSymlinksInPath().path], "gh pr create should have run once in the task worktree: \(createCalls)")
        try assert(try runGitOutput(worktree, "rev-parse", "HEAD") == branchHead, "The task branch is unchanged")
        try assert(try runGitOutput(fixture.primary, "rev-parse", "main") == targetHead, "The target is unchanged")
        let branch = try unwrap(completedRecord["branch"] as? String, "the branch")
        try assert(try runGitOutput(fixture.primary, "ls-remote", "--heads", "origin", branch) == "\(branchHead)\trefs/heads/\(branch)",
                   "A conflicted task branch should still be published for PR creation.")
        _ = try waitFor(prButtonID, timeout: .seconds(10)) { $0.enabled }
        try assert((try taskRecord(id: taskID)?["repositoryWorktrees"] as? [[String: Any]])?.first?["pullRequestNumber"] == nil, "No PR is linked after the failure")

        let codexExecutable = try unwrap(codexFixtureExecutable)
        let turnPrompts = ((try? String(contentsOf: URL(fileURLWithPath: codexExecutable + ".turn-starts"), encoding: .utf8)) ?? "").split(separator: "\n")
            .compactMap { (try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any])?["text"] as? String }
        let summaryPrompt = try unwrap(turnPrompts.last { $0.hasPrefix("Write a very concise GitHub pull request description.") }, "PR creation should ask the provider for its description.")
        try assert(summaryPrompt.hasPrefix("\(descriptionPrompt)\n\nTask: PR conflict choice UI\n\nConversation:\n"), summaryPrompt)

        // The fixture creates PR 501 on the retry and reports it conflicting: once it is
        // linked, the board's review probe colours its number red, with no conflict action.
        try "501=conflicting\n".write(to: URL(fileURLWithPath: try unwrap(ghEnvironment["PLAYHOUSE_E2E_GH_STATE_PATH"])), atomically: true, encoding: .utf8)
        try click(revealOnBoard(prButtonID))
        let linkedPRID = "task-pr-link-\(taskID)-501"
        _ = try waitFor(linkedPRID, timeout: .seconds(15))
        try assert((try taskRecord(id: taskID)?["repositoryWorktrees"] as? [[String: Any]])?.first?["pullRequestNumber"] as? Int == 501, "PR 501 is linked")
        try waitUntil(timeout: .seconds(40), "The linked conflicting PR's number should show red.") {
            if try query(linkedPRID)?.value == "red" { return true }
            try activateOtherAppThenReturn()
            return staysFalse(for: Self.prCheckCooldown + 1) { (try? self.query(linkedPRID))??.value == "red" } == false
        }
        try assert(try queryAll("task-resolve-pr-conflicts-*").isEmpty, "The card offers no separate conflict action; Green mode fixes conflicts.")
        try attach("A linked conflicting PR shows red with no conflict action (card)", elementID: "task-card-\(taskID)")
    }

    // case-contract: test_review_probe_failure_alerts_only_while_in_review | A Review task whose linked pull request probe fails reports it: `task pr status` fails as operation_failed with the GitHub CLI's error, and the board raises its Pull request operation failed alert naming that error. Once the task moves to Done with --allow-unmerged, which removes its worktree, it is Done with no worktree left, a board probe that was already running when it moved raises no alert, and `task pr status` of the Done task lists only its recorded pull request, without probing, instead of the GitHub CLI's error. An event monitor for a confirmed merge of that task remains idle.
    func test_review_probe_failure_alerts_only_while_in_review() throws {
        codexFixtureExecutable = try makeCodexFixture(emptyQuestions: false).path
        // PR 999 is never probed, so every probe of 123 waits for it, then fails: a probe error
        // that holds for about two seconds before it is reported. The first launch gets it too:
        // a task in Review is checked for pull requests its agent opened, even in Manual mode.
        let ghEnvironment = try makeGitHubStateFixture(expectedNumbers: [123, 999])
        try launchApp(defaultParent: fixture.parent.path, environmentOverrides: ghEnvironment)
        let created = try unwrap(try runCLI([
            "task", "create", "--title", "Review probe failure UI", "--prompt", Self.fixtureTaskPrompt, "--repo", fixture.primary.path,
            "--merge-target", "\(fixture.primary.path)=main",
        ])["result"] as? [String: Any], "the created task")
        let taskID = try unwrap(created["id"] as? String, "the task id")
        try setPullRequestMode("manual", taskID: taskID)
        try openTask(named: "Review probe failure UI")
        try completeCurrentTaskWithFixtureAnswers(taskTitle: "Review probe failure UI")
        try click(waitFor("back-to-board-button"))
        try waitUntil(timeout: .seconds(10), "The task is in Review") { (try? self.taskRecord(id: taskID)?["status"] as? String) == "Review" }
        let worktreePath = try unwrap((try taskRecord(id: taskID)?["repositoryWorktrees"] as? [[String: Any]])?.first?["worktreePath"] as? String, "the worktree")
        terminateApp()
        try seedTaskPullRequest(taskID: taskID, number: 123, url: "https://github.com/playhouse-test/fixture/pull/123")

        let config = try monitorConfig(name: "Wait for confirmed merge", eventTrigger: [
            "name": "task.pullRequestMerged", "fields": ["taskID": taskID]
        ])
        let monitorID = try createMonitor(config)
        let startedDirectory = URL(fileURLWithPath: try unwrap(ghEnvironment["PLAYHOUSE_E2E_GH_STARTED_DIRECTORY"]))
        let started = startedDirectory.appendingPathComponent("123")
        try launchApp(defaultParent: fixture.parent.path, environmentOverrides: ghEnvironment.merging(Self.prCheckCooldownEnvironment) { $1 })
        let message = try waitForAlert(title: "Pull request operation failed", timeout: .seconds(15))
        try assert(message.contains("did not run in parallel"), "The alert names the probe's error: \(message)")
        try attach("A failed probe of a Review task raises the alert")
        try dismissAlert("OK")
        // A trailing probe may still be held; let it report (the task is still in Review, so it
        // may alert again) before the probe this step times against the move.
        if try !staysFalse(for: 4, { try query("alert") != nil }) {
            try dismissAlert("OK")
        }

        // A probe already running when the task moves to Done fails after its worktree is gone.
        try? FileManager.default.removeItem(at: started)
        try waitUntil(timeout: .seconds(40), "A focus probe of the Review task should start.") {
            if FileManager.default.fileExists(atPath: started.path) { return true }
            try activateOtherAppThenReturn()
            return staysFalse(for: Self.prCheckCooldown + 1) { FileManager.default.fileExists(atPath: started.path) } == false
        }
        try assert((try runCLI(["task", "move", taskID, "Done", "--allow-unmerged"])["result"] as? [String: Any])?["status"] as? String == "Done", "The task moves to Done")
        try assert(!FileManager.default.fileExists(atPath: worktreePath), "Moving to Done removes the worktree the running probe reads.")
        try waitForAbsence("task-card-\(taskID)", timeout: .seconds(10))
        // The held probe fails about two seconds after it started; give its result time to land.
        try assert(staysFalse(for: 5) { try query("alert") != nil }, "A probe that failed after its task left Review raises no alert.")
        try attach("No alert for a probe that failed after the task moved to Done")
        let doneStates = try runCLI(["task", "pr", "status", taskID], extraEnvironment: ghEnvironment)["result"] as? [[String: Any]]
        try assert(doneStates?.compactMap { $0["number"] as? Int } == [123], "A Done task whose worktree was removed lists only its recorded pull request, without probing GitHub: \(String(describing: doneStates))")
        try assert(doneStates?.first?["past"] == nil, "The recorded PR is not a past one")
        try monitorsPopover()
        _ = try waitFor("monitor-status-\(monitorID)", containing: "Never run")
    }
    // case-contract: test_done_task_accepts_follow_up_conversation | A Done task keeps its conversation open: the UI shows the composer with an archived hint saying a follow-up reopens the task in a fresh worktree from the merge target, instead of a read-only notice; its changes read reports no changes rather than a Git error for the removed worktree, and switching its provider is rejected. A follow-up sent from a Done task moves it back to In Progress before the turn starts, so it shows in the board's In Progress column while the agent works, with a fresh worktree renewed for the removed one. The real provider turn runs in that fresh worktree and is told it as an active task worktree rather than that the task is archived; its completed outcome moves the task to Review, the removed worktree stays removed, and the follow-up and its reply persist in the history across fresh reads. A Done task with no worktree to renew (one with only a context root) reopens to In Progress for its follow-up the same way, keeps that root, and its completed outcome moves it to Review. Archive search excludes the task after it reopens and finds its follow-up message once the task is archived again.
    func test_done_task_accepts_follow_up_conversation() throws {
        codexFixtureExecutable = try makeCodexFixture(emptyQuestions: false).path
        try launchApp(defaultParent: fixture.parent.path)
        let created = try unwrap(try runCLI([
            "task", "create", "--title", "Archived follow-up UI", "--prompt", Self.fixtureTaskPrompt,
            "--repo", fixture.primary.path, "--merge-target", "\(fixture.primary.path)=main",
        ])["result"] as? [String: Any], "the created task")
        let taskID = try unwrap(created["id"] as? String, "the task id")
        try openTask(named: "Archived follow-up UI")
        try completeCurrentTaskWithFixtureAnswers(taskTitle: "Archived follow-up UI")
        let record = try unwrap((try taskRecord(id: taskID)?["repositoryWorktrees"] as? [[String: Any]])?.first, "the repository")
        let worktreePath = try unwrap(record["worktreePath"] as? String, "the worktree")
        let repositoryPath = try unwrap(record["repositoryPath"] as? String, "the repository path")
        try click(waitFor("back-to-board-button"))
        try moveTaskToDone(taskID: taskID)
        try assert(!FileManager.default.fileExists(atPath: worktreePath), "Moving to Done removes the managed worktree before the follow-up.")
        try click(waitFor("done-archive-button"))
        try replaceText(in: waitFor("done-archive-search"), with: "fixture-secret")
        try click(waitFor("done-archive-task-\(taskID)", timeout: .seconds(10)), atX: 0.5, y: 0.5)
        let hint = try waitFor("archived-conversation-follow-up-hint", timeout: .seconds(10))
        try assert(try queryAll("archived-conversation-follow-up-hint").count == 1, "The icon and text form a single accessible hint.")
        let hintText = accessibleLabelOrValue(of: hint)
        try assert(hintText.contains("a follow-up reopens this task in a fresh worktree from main"), "The hint names the merge target: \(hintText)")
        _ = try waitFor("workspace-changes-empty", timeout: .seconds(10))
        try assert(try query("workspace-changes-error") == nil, "A Done task shows no Git error for its removed worktree.")
        try assert(try query("archived-conversation-read-only") == nil, "A Done task's conversation is no longer read only.")
        _ = try waitFor("message-composer", timeout: .seconds(10))
        let providerMenu = try waitFor("conversation-provider-menu", timeout: .seconds(10))
        try assert(!providerMenu.enabled, "A Done task still offers no provider switch.")
        let doneSwitch = try runCLI(["conversation", "provider", taskID, "set", "claude"], expectedStatus: 2)
        try assert(((doneSwitch["error"] as? [String: Any])?["message"] as? String ?? "").contains("Done tasks are closed"), "Switching a Done task's provider is rejected: \(doneSwitch)")
        try attach("Done task keeps its composer with the archived follow-up hint")
        try attach("Archived hint says a follow-up reopens the task", elementID: "archived-conversation-follow-up-hint")

        let question = "Which files did this archived task change?"
        var freshWorktreePath: String?
        try completeCurrentTaskWithFixtureAnswers(
            taskTitle: "Archived follow-up UI",
            prompt: question,
            whileTurnHeld: { [self] in
                // While the agent works on the follow-up, the task is back on the board.
                let running = try unwrap(taskRecord(id: taskID), "the running task")
                try assert(running["status"] as? String == "In Progress", "A follow-up moves the Done task back to In Progress.")
                let fresh = try unwrap((running["repositoryWorktrees"] as? [[String: Any]])?.first?["worktreePath"] as? String, "the fresh worktree")
                try assert(fresh != worktreePath, "The reopened task works in a fresh worktree.")
                try assert(FileManager.default.fileExists(atPath: fresh), "The fresh worktree exists while the follow-up runs.")
                freshWorktreePath = fresh
                try waitForAbsence("archived-conversation-follow-up-hint", timeout: .seconds(10))
                try assertTaskVisible("Archived follow-up UI", inColumn: "In Progress")
                try attach("Follow-up moves the Done task back to In Progress")
                try attach("Reopened task card in the In Progress column", elementID: "task-card-\(taskID.uppercased())")
                try openTask(named: "Archived follow-up UI")
            }
        )
        func followUpReplyBelowQuestion() throws -> Bool {
            guard let sent = try query("user-message-*", containing: question) else { return false }
            return try queryAll("assistant-message-*", containing: "Answers received: Blue / fixture-secret.").contains { $0.top > sent.bottom }
        }
        _ = try waitFor("user-message-*", containing: question, timeout: .seconds(10))
        try waitUntil(timeout: .seconds(10), "The follow-up's reply appears below the follow-up question.") { try followUpReplyBelowQuestion() }
        let freshWorktree = try unwrap(freshWorktreePath, "the fresh worktree")
        let history = try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: try unwrap(codexFixtureExecutable) + ".history"))) as? [String: Any]
        let followUp = try unwrap((history?["turns"] as? [[String: Any]])?.last, "the follow-up turn")
        try assert((followUp["userMessage"] as? String ?? "").contains(question), "The follow-up turn carries the question")
        try assert(followUp["cwd"] as? String == freshWorktree, "The follow-up runs in the fresh worktree.")
        let instructions = try unwrap((history?["threadResumeDeveloperInstructions"] as? [Any])?.last as? String, "the developer instructions")
        try assert(!instructions.contains("This task is Done (archived)"), "The follow-up runs as an active task.")
        try assert(instructions.contains("Active task worktrees for edits: \(repositoryPath) -> \(freshWorktree)"), instructions)
        try assert(try query("archived-conversation-follow-up-hint") == nil, "The reopened task shows no archived hint")
        try attach("Reopened task answers the follow-up in Review")
        try assertTaskVisible("Archived follow-up UI", inColumn: "Review")
        let current = try unwrap(taskRecord(id: taskID), "the task")
        try assert(current["status"] as? String == "Review", "The follow-up's completed outcome moves the reopened task to Review.")
        try assert((current["repositoryWorktrees"] as? [[String: Any]])?.first?["worktreePath"] as? String == freshWorktree, "The task keeps its fresh worktree")
        try assert(!FileManager.default.fileExists(atPath: worktreePath), "The removed worktree stays removed.")
        // A fresh history load keeps the follow-up and both replies.
        try openTask(named: "Archived follow-up UI")
        _ = try waitFor("user-message-*", containing: question, timeout: .seconds(10))
        try waitUntil(timeout: .seconds(10), "The follow-up's reply persists below it in the reopened conversation.") { try followUpReplyBelowQuestion() }
        try attach("Reopened task keeps the follow-up and its reply")
        try click(waitFor("back-to-board-button"))

        try click(waitFor("done-archive-button"))
        try replaceText(in: waitFor("done-archive-search"), with: "fixture-secret")
        _ = try waitFor("done-archive-empty-state", timeout: .seconds(10))
        try click(waitFor("clear-archive-search-button"))
        try click(waitFor("close-done-archive-button"))
        try moveTaskToDone(taskID: taskID)
        try click(waitFor("done-archive-button"))
        try replaceText(in: waitFor("done-archive-search"), with: "files did this archived")
        _ = try waitFor("done-archive-task-\(taskID)", timeout: .seconds(10))
        try click(waitFor("clear-archive-search-button"))
        try click(waitFor("close-done-archive-button"))

        // A task with only a context root has no worktree to renew; its follow-up still reopens it.
        let rooted = try unwrap(try runCLI([
            "task", "create", "--title", "Archived rooted follow-up UI", "--prompt", Self.fixtureTaskPrompt, "--root", fixture.primary.path,
        ])["result"] as? [String: Any], "the rooted task")
        let rootedID = try unwrap(rooted["id"] as? String, "its id")
        try openTask(named: "Archived rooted follow-up UI")
        try completeCurrentTaskWithFixtureAnswers(taskTitle: "Archived rooted follow-up UI")
        try click(waitFor("back-to-board-button"))
        try moveTaskToDone(taskID: rootedID)
        try click(waitFor("done-archive-button"))
        try click(waitFor("done-archive-task-\(rootedID)", timeout: .seconds(10)), atX: 0.5, y: 0.5)
        _ = try waitFor("archived-conversation-follow-up-hint", timeout: .seconds(10))
        try completeCurrentTaskWithFixtureAnswers(taskTitle: "Archived rooted follow-up UI", prompt: "One more question.", whileTurnHeld: { [self] in
            let running = try unwrap(taskRecord(id: rootedID), "the running rooted task")
            try assert(running["status"] as? String == "In Progress", "A follow-up reopens a Done task that has no worktree to renew.")
            try assert((running["repositoryWorktrees"] as? [Any])?.count == 0, "The rooted task has no worktree")
            try assert(running["workspaceRoots"] as? [String] == [fixture.primary.path], "The rooted task keeps its root")
            try assertTaskVisible("Archived rooted follow-up UI", inColumn: "In Progress")
            // As the macOS helper's reloadConversationAfterTurn, the conversation opens again for the reply.
            try openTask(named: "Archived rooted follow-up UI")
        })
        try assertTaskVisible("Archived rooted follow-up UI", inColumn: "Review")
        try assert(try taskRecord(id: rootedID)?["status"] as? String == "Review", "The rooted follow-up reaches Review")
    }

    // case-contract: test_done_task_follow_up_reopen_failure_keeps_task_done | A follow-up to a Done task whose merge target no longer exists cannot renew its removed worktree: the send fails with the missing merge target error, the task stays Done with no new worktree and no provider turn, and the follow-up is not left pending as a submitted prompt, so the UI composer keeps its text.
    func test_done_task_follow_up_reopen_failure_keeps_task_done() throws {
        codexFixtureExecutable = try makeCodexFixture(emptyQuestions: false).path
        let target = "reopen-failure-target"
        try runGit(fixture.primary, "branch", target, "main")
        try launchApp(defaultParent: fixture.parent.path)
        let created = try unwrap(try runCLI([
            "task", "create", "--title", "Reopen failure UI", "--prompt", Self.fixtureTaskPrompt,
            "--repo", fixture.primary.path, "--merge-target", "\(fixture.primary.path)=\(target)",
        ])["result"] as? [String: Any], "the created task")
        let taskID = try unwrap(created["id"] as? String, "the task id")
        try openTask(named: "Reopen failure UI")
        try completeCurrentTaskWithFixtureAnswers(taskTitle: "Reopen failure UI")
        let record = try unwrap((try taskRecord(id: taskID)?["repositoryWorktrees"] as? [[String: Any]])?.first, "the repository")
        let worktreePath = try unwrap(record["worktreePath"] as? String, "the worktree")
        try click(waitFor("back-to-board-button"))
        try moveTaskToDone(taskID: taskID)
        try assert(!FileManager.default.fileExists(atPath: worktreePath), "Done removes the worktree")
        try runGit(fixture.primary, "branch", "-D", target)
        let historyURL = URL(fileURLWithPath: try unwrap(codexFixtureExecutable) + ".history")
        let turnsBefore = ((try JSONSerialization.jsonObject(with: Data(contentsOf: historyURL)) as? [String: Any])?["turns"] as? [Any])?.count
        try click(waitFor("done-archive-button"))
        try click(waitFor("done-archive-task-\(taskID)", timeout: .seconds(10)), atX: 0.5, y: 0.5)
        _ = try waitFor("archived-conversation-follow-up-hint", timeout: .seconds(10))
        let followUp = "Can you follow up on this?"
        try click(waitFor("message-composer"))
        try type(followUp)
        try click(waitFor("send-message-button"))
        let error = try waitFor("codex-chat-error", timeout: .seconds(15))
        try assert(accessibleLabelOrValue(of: error).contains("The merge target '\(target)' doesn't exist"), accessibleLabelOrValue(of: error))
        _ = try waitFor("message-composer", timeout: .seconds(10)) { $0.label == followUp }
        try assert(try query("archived-conversation-follow-up-hint") != nil, "The task stays archived.")
        try attach("Failed reopen keeps the Done task and the follow-up")
        try attach("Missing merge target error", elementID: "codex-chat-error")
        let current = try unwrap(taskRecord(id: taskID), "the task")
        try assert(current["status"] as? String == "Done", "A follow-up that cannot reopen the task leaves it Done.")
        try assert((current["repositoryWorktrees"] as? [[String: Any]])?.first?["worktreePath"] as? String == worktreePath, "A failed reopen creates no worktree.")
        try assert(current["pendingSubmittedPrompt"] as? String == nil, "The failed follow-up is not left pending.")
        let turnsAfter = ((try JSONSerialization.jsonObject(with: Data(contentsOf: historyURL)) as? [String: Any])?["turns"] as? [Any])?.count
        try assert(turnsAfter == turnsBefore, "No provider turn runs.")
        try click(waitFor("back-to-board-button"))
    }

    // case-contract: test_done_task_follow_up_setup_failure_restores_draft | A Done task with only a context folder reopens without creating a worktree, but if that folder disappears and no default parent is configured, a bridge follow-up send fails before a provider turn starts; the task moves to Waiting Response, and the submitted prompt returns to its draft. The test then restores the folder so the UI can reopen the task and display the returned draft.
    func test_done_task_follow_up_setup_failure_restores_draft() throws {
        codexFixtureExecutable = try makeCodexFixture(emptyQuestions: false).path
        let contextRoot = dataDirectory.appendingPathComponent("removed-follow-up-context", isDirectory: true)
        try FileManager.default.createDirectory(at: contextRoot, withIntermediateDirectories: true)
        try launchApp(defaultParent: fixture.parent.path)
        let created = try unwrap(try runCLI([
            "task", "create", "--title", "Missing follow-up root UI", "--prompt", Self.fixtureTaskPrompt, "--root", contextRoot.path,
        ])["result"] as? [String: Any], "the created task")
        let taskID = try unwrap(created["id"] as? String, "the task id")
        try openTask(named: "Missing follow-up root UI")
        try completeCurrentTaskWithFixtureAnswers(taskTitle: "Missing follow-up root UI")
        try click(waitFor("back-to-board-button"))
        try moveTaskToDone(taskID: taskID)
        try click(waitFor("done-archive-button"))
        try click(waitFor("done-archive-task-\(taskID)", timeout: .seconds(10)), atX: 0.5, y: 0.5)
        _ = try waitFor("message-composer", timeout: .seconds(10))
        try FileManager.default.removeItem(at: contextRoot)
        _ = try runCLI(["settings", "clear-parent"])
        let followUp = "Follow up after the context folder vanished."
        let failure = try runCLI(["conversation", "send", taskID, "--message", followUp], expectedStatus: 1)
        try assert(((failure["error"] as? [String: Any])?["message"] as? String ?? "").lowercased().contains("suggests repositories from"), "The send fails on the missing folder: \(failure)")
        let current = try unwrap(taskRecord(id: taskID), "the task")
        try assert(current["status"] as? String == "Waiting Response", "The task waits for a response")
        try assert(current["pendingSubmittedPrompt"] as? String == nil, "Nothing is left pending")
        try assert(current["hasUnsentDraft"] as? Bool == true, "The prompt returns as a draft")
        try assert(current["savedPrompt"] as? String == followUp, "The draft is the follow-up")
        try assert((current["repositoryWorktrees"] as? [Any])?.count == 0, "No worktree was created")
        try FileManager.default.createDirectory(at: contextRoot, withIntermediateDirectories: true)
        try click(waitFor("back-to-board-button"))
        try assertTaskVisible("Missing follow-up root UI", inColumn: "Waiting Response")
        try attach("Failed archived follow-up moves to Waiting Response")
        try attach("Task card in Waiting Response after setup fails", elementID: "task-card-\(taskID.uppercased())")
        try openTask(named: "Missing follow-up root UI")
        _ = try waitFor("message-composer", timeout: .seconds(10)) { $0.label == followUp }
        try attach("Failed setup restores the follow-up in the composer")
        try attach("Restored follow-up draft in the composer", elementID: "message-composer")
    }
}

extension LinuxUIFixture {
    static let cases04: [String: LinuxUICase] = [
        "test_done_task_accepts_follow_up_conversation": { try $0.test_done_task_accepts_follow_up_conversation() },
        "test_done_task_follow_up_reopen_failure_keeps_task_done": { try $0.test_done_task_follow_up_reopen_failure_keeps_task_done() },
        "test_done_task_follow_up_setup_failure_restores_draft": { try $0.test_done_task_follow_up_setup_failure_restores_draft() },
        "test_task_pr_merge_mode_merges_green_pull_request": { try $0.test_task_pr_merge_mode_merges_green_pull_request() },
        "test_task_pr_conflicts_detect_without_mutation": { try $0.test_task_pr_conflicts_detect_without_mutation() },
        "test_review_probe_failure_alerts_only_while_in_review": { try $0.test_review_probe_failure_alerts_only_while_in_review() },
        "test_green_mode_fixes_pull_request_conflicts_with_custom_prompts": { try $0.test_green_mode_fixes_pull_request_conflicts_with_custom_prompts() },
        "test_task_pr_autopilot_fixes_red_pull_request_until_green": { try $0.test_task_pr_autopilot_fixes_red_pull_request_until_green() },
        "test_pull_request_mode_chosen_in_review_opens_pull_request": { try $0.test_pull_request_mode_chosen_in_review_opens_pull_request() },
        "test_pull_request_mode_preset_in_backlog_merges_after_start": { try $0.test_pull_request_mode_preset_in_backlog_merges_after_start() },
        "test_task_auto_pr_toggle_creates_pull_request_on_review": { try $0.test_task_auto_pr_toggle_creates_pull_request_on_review() },
    ]
}

