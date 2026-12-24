import Foundation

/// Pull requests linked to a task by URL alone, with no worktree: the GTK ports of the
/// macOS cases of the same names.
extension LinuxUIFixture {
    /// A bare repository standing in for a GitHub repository: `main` and each of `branches`
    /// one commit ahead of it, as open pull requests' heads.
    private func makeGitHubRemoteLinked(_ name: String, branches: [String]) throws -> URL {
        let seed = dataDirectory.appendingPathComponent("\(name)-seed", isDirectory: true)
        try FileManager.default.createDirectory(at: seed, withIntermediateDirectories: true)
        let identity = ["-c", "user.email=playhouse-ui-test@example.invalid", "-c", "user.name=Playhouse UI Test"]
        _ = try runGitOutput(seed, ["init", "-q", "--initial-branch=main"])
        try "\(name) baseline.\n".write(to: seed.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
        _ = try runGitOutput(seed, ["add", "README.md"])
        _ = try runGitOutput(seed, identity + ["commit", "-q", "-m", "Baseline"])
        for branch in branches {
            _ = try runGitOutput(seed, ["checkout", "-q", "-b", branch, "main"])
            try "\(branch) change.\n".write(to: seed.appendingPathComponent("\(branch).txt"), atomically: true, encoding: .utf8)
            _ = try runGitOutput(seed, ["add", "\(branch).txt"])
            _ = try runGitOutput(seed, identity + ["commit", "-q", "-m", "Work on \(branch)"])
        }
        _ = try runGitOutput(seed, ["checkout", "-q", "main"])
        let bare = dataDirectory.appendingPathComponent("\(name).git", isDirectory: true)
        _ = try runGitOutput(dataDirectory, ["clone", "-q", "--bare", seed.path, bare.path])
        return bare
    }

    /// A local clone whose origin reads as https://github.com/<repository>.git while
    /// fetches and pushes go to the bare repository.
    private func cloneAsGitHubLinked(_ bare: URL, to destination: URL, repository: String) throws {
        _ = try runGitOutput(dataDirectory, ["clone", "-q", bare.path, destination.path])
        _ = try runGitOutput(destination, ["remote", "set-url", "origin", "https://github.com/\(repository).git"])
        _ = try runGitOutput(destination, ["config", "url.\(bare.path).insteadOf", "https://github.com/\(repository).git"])
    }

    private func linkedNumbersLinked(_ taskID: String) throws -> [Int] {
        ((try taskRecord(id: taskID)?["linkedPullRequests"] as? [[String: Any]]) ?? []).compactMap { $0["number"] as? Int }
    }

    private func worktreesLinked(_ taskID: String) throws -> [[String: Any]] {
        (try taskRecord(id: taskID)?["repositoryWorktrees"] as? [[String: Any]]) ?? []
    }

    private func errorMessageLinked(_ response: [String: Any]) -> String {
        (response["error"] as? [String: Any])?["message"] as? String ?? ""
    }

    private func resolvedLinked(_ path: String?) -> String? {
        path.map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path }
    }

    // case-contract: test_task_pr_link_by_url_without_worktree | `task pr link <task-id> --url <pr-url>` with no `--worktree` or `--repo` links any GitHub pull request to the task by its URL alone, reading it from GitHub without a checkout, and `task get` lists it under linkedPullRequests with its repository (owner/name), number and head branch while no worktree holds it; a URL that isn't a GitHub pull request is rejected as invalid_argument and one GitHub can't find fails, each leaving the task unchanged, and linking the same URL again keeps one record. `task pr status` lists it as linkOnly with its checks and health read from GitHub by URL (red for failing checks), and one GitHub reports closed is listed closed; `task pr conflicts` names a conflicting one as owner/name#N. The task card shows it as a #N link valued by that health, and the task header shows it beside the repository chips in a chip like theirs that shows the GitHub repository's name without its owner, `linked`, as text before its #N link, one chip per repository holding each of that repository's URL-linked pull requests. `task repository add-worktree --existing-branch <branch>` checks out the branch origin already has, tracking it, with no new branch, and the link-only pull request of that repository and branch moves onto the new worktree so one record remains, after which the header links it inside that worktree's chip; linking a pull request whose repository and branch match a worktree the task already has attaches it to that worktree at once. `task pr unlink` removes a link-only pull request and refuses one a worktree holds. Moving the task to Done is refused while a link-only pull request is unmerged, naming it, and `--allow-unmerged` moves it to Done. A confirmed merge stays a single event when its linked record moves onto a worktree, and a closed unmerged link emits no merge event.
    func test_task_pr_link_by_url_without_worktree() throws {
        codexFixtureExecutable = try makeCodexFixture(emptyQuestions: false).path
        let ghEnvironment = try makeGitHubStateFixture(expectedNumbers: [])
        let stateURL = URL(fileURLWithPath: try unwrap(ghEnvironment["PLAYHOUSE_E2E_GH_STATE_PATH"], "gh state"))
        let detectLogURL = URL(fileURLWithPath: try unwrap(ghEnvironment["PLAYHOUSE_E2E_GH_DETECT_LOG"], "gh detect log"))
        let bare = try makeGitHubRemoteLinked("linked-remote", branches: ["feature-731", "feature-735"])
        let local = dataDirectory.appendingPathComponent("linked-local", isDirectory: true)
        try cloneAsGitHubLinked(bare, to: local, repository: "playhouse-test/linked")
        try launchApp(defaultParent: fixture.parent.path, environmentOverrides: ghEnvironment)
        let created = try unwrap(try runCLI(["task", "create", "--title", "Link by URL UI", "--prompt", "Fixture task description."])["result"] as? [String: Any], "created task")
        let taskID = try unwrap(created["id"] as? String, "task ID")
        try openTask(named: "Link by URL UI")
        try completeCurrentTaskWithFixtureAnswers(taskTitle: "Link by URL UI")
        try click(waitFor("back-to-board-button"))
        let base = "https://github.com/playhouse-test/linked/pull/"
        let states = "head.feature-731=731\n731.checks=failure\nhead.gone-branch=732\n732.closed=true\nhead.feature-735=735\nhead.elsewhere=736\n"
        try states.write(to: stateURL, atomically: true, encoding: .utf8)
        func watch(_ number: Int) throws -> String {
            let config = try monitorConfig(name: "Confirmed merge #\(number)", eventTrigger: [
                "name": "task.pullRequestMerged", "fields": ["taskID": taskID, "number": number]
            ])
            return try createMonitor(config)
        }
        let mergedEvent = try watch(731)
        let closedEvent = try watch(732)
        let link = ["task", "pr", "link", taskID, "--url"]

        try assertCLIError(try runCLI(link + ["https://github.com/playhouse-test/linked/issues/731"], expectedStatus: 2, extraEnvironment: ghEnvironment), code: "invalid_argument")
        let missing = try runCLI(link + [base + "799"], expectedStatus: 1, extraEnvironment: ghEnvironment)
        try assert(missing["ok"] as? Bool == false, "A pull request GitHub can't find is rejected")
        try assert(try linkedNumbersLinked(taskID) == [], "Failed links change nothing.")

        let linked = try unwrap(try runCLI(link + [base + "731"], extraEnvironment: ghEnvironment)["result"] as? [String: Any], "linked task")
        try assert((linked["repositoryWorktrees"] as? [Any])?.count == 0, "A URL-only link needs no worktree.")
        let record = try unwrap((linked["linkedPullRequests"] as? [[String: Any]])?.first, "link-only record")
        try assert(record["repository"] as? String == "playhouse-test/linked", "The record names its repository")
        try assert(record["number"] as? Int == 731 && record["headRefName"] as? String == "feature-731", "The record holds its number and head branch")
        try assert(((try? String(contentsOf: detectLogURL, encoding: .utf8)) ?? "").contains("\tpr view \(base)731 --json"), "The pull request is read from GitHub by its URL.")
        _ = try runCLI(link + [base + "731"], extraEnvironment: ghEnvironment)
        try assert(try linkedNumbersLinked(taskID) == [731], "Linking the same URL again keeps one record.")
        _ = try runCLI(link + [base + "732"], extraEnvironment: ghEnvironment)
        try assert(try linkedNumbersLinked(taskID) == [731, 732], "Both link-only pull requests are kept")

        let status = try unwrap(try runCLI(["task", "pr", "status", taskID], extraEnvironment: ghEnvironment)["result"] as? [[String: Any]], "status")
        let open = try unwrap(status.first { $0["number"] as? Int == 731 }, "status of #731")
        try assert(open["linkOnly"] as? Bool == true && open["worktreePath"] as? String == "", "The status marks it link-only")
        try assert(open["repositoryPath"] as? String == "playhouse-test/linked" && open["branch"] as? String == "feature-731", "The status names its repository and branch")
        try assert(open["health"] as? String == "red" && open["failingChecks"] as? [String] == ["fixture-ci"], "Failing checks read red")
        try assert(status.first { $0["number"] as? Int == 732 }?["closed"] as? Bool == true, "A closed link-only pull request is listed closed.")
        try (states + "731=conflicting\n").write(to: stateURL, atomically: true, encoding: .utf8)
        let conflicts = try unwrap(try runCLI(["task", "pr", "conflicts", taskID], extraEnvironment: ghEnvironment)["result"] as? [String: Any], "conflicts")
        try assert(conflicts["repositories"] as? [String] == ["playhouse-test/linked#731"], "Conflicts name owner/name#N")
        try states.write(to: stateURL, atomically: true, encoding: .utf8)

        // The card shows the link-only pull request, valued by the checks GitHub reports.
        let cardLink = "task-pr-link-\(taskID)-731"
        _ = try waitFor(cardLink, timeout: .seconds(20)) { $0.value == "red" }
        _ = try revealOnBoard(cardLink)
        try attach("Link-only pull request on the card")
        try attach("The card's link-only pull request, red for failing checks", elementID: "task-card-\(taskID)")

        // The header shows them in one chip like a repository's, naming their GitHub
        // repository before their numbers, since no worktree holds them.
        try openTask(named: "Link by URL UI")
        let linkOnlyLink = try waitFor("task-header-pr-link-731", timeout: .seconds(10)) { $0.value == "open" }
        try assert(linkOnlyLink.name == "Pull request #731", "The link keeps its name: \(linkOnlyLink.name)")
        try assert(try query("conversation-repository-chip-linked-local") == nil, "No worktree holds it yet.")
        let linkOnlyChip = try waitFor("task-header-pr-chip-linked", timeout: .seconds(10))
        let linkOnlyName = try waitFor("task-header-pr-repository-linked")
        try assert(accessibleLabelOrValue(of: linkOnlyName) == "linked", "The chip names the GitHub repository, without its owner: \(accessibleLabelOrValue(of: linkOnlyName))")
        try assert(holdsLinked(linkOnlyChip, linkOnlyLink) && holdsLinked(linkOnlyChip, linkOnlyName), "The name and number sit inside the chip.")
        try assert(linkOnlyName.right <= linkOnlyLink.left + 1, "The name comes before the number.")
        let secondLink = try waitFor("task-header-pr-link-732")
        try assert(holdsLinked(linkOnlyChip, secondLink), "Both of the repository's pull requests share its one chip.")
        try assert(linkOnlyLink.right <= secondLink.left + 1, "In the order they were linked.")
        try assert(try queryAll("task-header-pr-repository-linked").count == 1, "One chip for the repository.")
        try attach("Task header shows the link-only pull request in a repository chip")
        try attach("The header's link-only pull request chip", elementID: "task-header-pr-chip-linked")

        try (states + "731=merged\n").write(to: stateURL, atomically: true, encoding: .utf8)
        _ = try runCLI(["task", "pr", "status", taskID], extraEnvironment: ghEnvironment)

        try waitUntil(timeout: .seconds(10), "The link-only merge reaches its monitor") {
            try self.monitorHistory(mergedEvent) == ["Poll action ran"]
        }

        // A worktree added by hand on the pull request's existing branch takes it over.
        let added = try unwrap(try runCLI([
            "task", "repository", "add-worktree", taskID, "--repo", local.path, "--existing-branch", "feature-731",
        ], extraEnvironment: ghEnvironment)["result"] as? [String: Any], "added worktree")
        let worktree = try unwrap((added["repositoryWorktrees"] as? [[String: Any]])?.first, "worktree")
        try assert(worktree["branch"] as? String == "feature-731" && worktree["pullRequestNumber"] as? Int == 731, "The worktree holds #731")
        try assert(worktree["pullRequestURL"] as? String == base + "731", "The worktree records the URL")
        try assert(((added["linkedPullRequests"] as? [[String: Any]]) ?? []).compactMap { $0["number"] as? Int } == [732], "The attached pull request has one record.")
        let worktreeURL = URL(fileURLWithPath: try unwrap(worktree["worktreePath"] as? String, "worktree path"))
        try assert(try runGitOutput(worktreeURL, "branch", "--show-current") == "feature-731", "No new branch is made.")
        try assert(try runGitOutput(worktreeURL, "rev-parse", "HEAD") == (try runGitOutput(bare, "rev-parse", "refs/heads/feature-731")), "The worktree is origin's branch.")
        try assert(try runGitOutput(worktreeURL, "rev-parse", "--abbrev-ref", "@{upstream}") == "origin/feature-731", "It tracks origin's branch")
        let chip = try waitFor("conversation-repository-chip-linked-local", timeout: .seconds(10))
        let headerLink = try waitFor("task-header-pr-link-731", timeout: .seconds(10)) { inner in holdsLinked(chip, inner) }
        try assert(holdsLinked(chip, headerLink), "The header now links the pull request inside the worktree's chip.")
        try assert(try queryAll("task-header-pr-link-731").count == 1, "One record, one link.")
        // The closed URL-linked pull request keeps the repository's chip, beside the worktree's and alike.
        let closedChip = try waitFor("task-header-pr-chip-linked", timeout: .seconds(10))
        try assert(!holdsLinked(closedChip, headerLink), "The attached pull request left the URL-linked chip.")
        try assert(accessibleLabelOrValue(of: try waitFor("task-header-pr-repository-linked")) == "linked", "The closed chip names its repository")
        let closedLink = try waitFor("task-header-pr-link-732")
        try assert(closedLink.value == "closed", "The closed chip's link is closed")
        try assert(holdsLinked(closedChip, closedLink), "The closed pull request sits in the repository's chip")
        try assert(abs(closedChip.height - chip.height) <= 1, "Both kinds of chip have the same height: \(closedChip.height) vs \(chip.height)")
        try assert(abs(closedChip.midY - chip.midY) <= 1, "Both kinds of chip sit on one line: \(closedChip.midY) vs \(chip.midY)")
        try attach("The attached pull request moves into the worktree's chip")
        try attach("The worktree's chip links the attached pull request", elementID: "conversation-repository-chip-linked-local")
        try attach("The header's worktree chip beside a URL-linked pull request's chip", elementID: "conversation-header")
        try click(waitFor("back-to-board-button"))

        _ = try runCLI(["task", "pr", "status", taskID], extraEnvironment: ghEnvironment)
        // A pull request whose branch a worktree already has attaches to it at once.
        let withWorktree = try unwrap(try runCLI([
            "task", "repository", "add-worktree", taskID, "--repo", local.path, "--existing-branch", "feature-735",
        ], extraEnvironment: ghEnvironment)["result"] as? [String: Any], "second worktree")
        try assert((withWorktree["repositoryWorktrees"] as? [[String: Any]])?[1]["pullRequestNumber"] as? Int == nil, "The new worktree holds no pull request yet")
        let attached = try unwrap(try runCLI(link + [base + "735"], extraEnvironment: ghEnvironment)["result"] as? [String: Any], "attached task")
        try assert((attached["repositoryWorktrees"] as? [[String: Any]])?[1]["pullRequestNumber"] as? Int == 735, "#735 attaches to its worktree at once")
        try assert(try linkedNumbersLinked(taskID) == [732], "Only #732 stays link-only")

        try assertCLIError(try runCLI(["task", "pr", "unlink", taskID, "--url", base + "731"], expectedStatus: 2), code: "invalid_argument")
        try assertCLIError(try runCLI(["task", "pr", "unlink", taskID, "--url", base + "798"], expectedStatus: 3), code: "not_found")
        _ = try runCLI(["task", "pr", "unlink", taskID, "--url", base + "732"])
        try assert(try linkedNumbersLinked(taskID) == [], "Unlinking persists.")

        // An unmerged link-only pull request holds Done back like any other.
        _ = try runCLI(link + [base + "736"], extraEnvironment: ghEnvironment)
        try (states + "731=merged\n735=merged\n").write(to: stateURL, atomically: true, encoding: .utf8)
        let refused = try runCLI(["task", "move", taskID, "Done"], expectedStatus: 1, extraEnvironment: ghEnvironment)
        try assertCLIError(refused, code: "invalid_transition")
        try assert(errorMessageLinked(refused).contains("#736") && !errorMessageLinked(refused).contains("#731"), errorMessageLinked(refused))
        let done = try unwrap(try runCLI(["task", "move", taskID, "Done", "--allow-unmerged"], extraEnvironment: ghEnvironment)["result"] as? [String: Any], "done task")
        try assert(done["status"] as? String == "Done", "--allow-unmerged moves it to Done")
        try assert(((done["linkedPullRequests"] as? [[String: Any]]) ?? []).compactMap { $0["number"] as? Int } == [736], "The Done task keeps its link-only pull request listed.")
        try monitorsPopover()
        _ = try waitFor("monitor-unread-\(mergedEvent)", containing: "1")
        try assert(monitorHistory(mergedEvent) == ["Poll action ran"], "One event across linked and worktree records")
        _ = try waitFor("monitor-status-\(closedEvent)", containing: "Never run")
        try attach("Only the confirmed linked pull request merge woke its monitor")
    }

    // case-contract: test_task_pr_autopilot_checks_out_link_only_pull_request | When autopilot must change a red pull request linked by URL alone, it finds the pull request's repository among those under the repository suggestions folder by its origin, or clones it there with `gh repo clone`, adds a task worktree that checks out the pull request's existing head branch as origin has it (no new branch, so pushes update the pull request), moves the pull request onto that worktree, and sends its fix turn naming the pull request, with the worktree among the task's workspace roots. A link-only pull request whose head lives in a fork is not checked out: the pass reports stalled, the task moves to Waiting Response with a reason naming the fork, and the pull request stays linked by URL with that problem, which `task pr status` reports and the task header's status message shows; a repository the clone can't reach does the same with GitHub's error. A green link-only pull request beside a red one, even a fork's, stays linked by URL and doesn't stop the fix. A merged link-only pull request shows merged and autopilot leaves it alone. The task card shows the mode picker for an open URL-linked pull request both without a worktree and alongside a merged PR on a worktree. Choosing Green in Review clones the missing repository and runs the fix turn when checkout succeeds, and reports the clone error when it fails. A URL-linked pull request shows as #N on the card, the same as a pull request on a worktree, and in the task header as a repository chip that shows its GitHub repository's name, `autopilot`, as text before #N, also beside a worktree's chip. Beside the merged worktree pull request, the two open URL-linked ones don't fit on the card, so all three move into the popover of its "3 PRs" button, the open ones first and the merged one last, while the mode picker stays on the card.
    func test_task_pr_autopilot_checks_out_link_only_pull_request() throws {
        let executable = try makeCodexFixture(emptyQuestions: false)
        codexFixtureExecutable = executable.path
        let ghEnvironment = try makeGitHubStateFixture(expectedNumbers: [])
        let stateURL = URL(fileURLWithPath: try unwrap(ghEnvironment["PLAYHOUSE_E2E_GH_STATE_PATH"], "gh state"))
        let detectLogURL = URL(fileURLWithPath: try unwrap(ghEnvironment["PLAYHOUSE_E2E_GH_DETECT_LOG"], "gh detect log"))
        let holdRelease = URL(fileURLWithPath: executable.path + ".hold-release")
        let turnActive = URL(fileURLWithPath: executable.path + ".turn-active")
        let turnRelease = URL(fileURLWithPath: executable.path + ".turn-release")
        defer {
            try? "Release the fixture turn.\n".write(to: turnRelease, atomically: true, encoding: .utf8)
            try? FileManager.default.removeItem(at: holdRelease)
        }
        let suggestions = dataDirectory.appendingPathComponent("suggestions", isDirectory: true)
        try FileManager.default.createDirectory(at: suggestions, withIntermediateDirectories: true)
        let clonedRemote = try makeGitHubRemoteLinked("autopilot-remote", branches: ["pr-741"])
        let localRemote = try makeGitHubRemoteLinked("existing-remote", branches: ["pr-744"])
        let existing = suggestions.appendingPathComponent("existing-clone", isDirectory: true)
        try cloneAsGitHubLinked(localRemote, to: existing, repository: "playhouse-test/existing")
        try launchApp(defaultParent: suggestions.path, environmentOverrides: ghEnvironment)
        let created = try unwrap(try runCLI(["task", "create", "--title", "Autopilot link-only UI", "--prompt", "Fixture task description."])["result"] as? [String: Any], "created task")
        let taskID = try unwrap(created["id"] as? String, "task ID")
        try openTask(named: "Autopilot link-only UI")
        try completeCurrentTaskWithFixtureAnswers(taskTitle: "Autopilot link-only UI")
        let link = ["task", "pr", "link", taskID, "--url"]
        func autopilot() throws -> [String: Any] {
            try unwrap(try runCLI(["task", "pr", "autopilot", taskID], extraEnvironment: ghEnvironment)["result"] as? [String: Any], "autopilot result")
        }
        func clones() -> [[String]] {
            ((try? String(contentsOf: detectLogURL, encoding: .utf8)) ?? "").components(separatedBy: "\n")
                .filter { $0.hasPrefix("clone\t") }.map { $0.components(separatedBy: "\t") }
        }
        /// Runs one autopilot pass whose fix turn the fixture holds, checks the task while it
        /// runs, then completes the turn and returns the pass's result.
        func heldAutopilotPass(fromPill: Bool = false, whileHeld: () throws -> Void) throws {
            try Data(Self.linuxFixtureHoldSeconds.utf8).write(to: holdRelease, options: .atomic)
            defer { try? FileManager.default.removeItem(at: holdRelease) }
            if fromPill {
                try click(waitFor("back-to-board-button"))
                _ = try revealOnBoard("task-pr-mode-\(taskID)")
                try selectPullRequestMode("autopilot", taskID: taskID)
            }
            let box = LinkedResultBox()
            let finished = DispatchGroup()
            if !fromPill {
                finished.enter()
                DispatchQueue.global().async {
                    box.value = (try? self.runCLI(["task", "pr", "autopilot", taskID], extraEnvironment: ghEnvironment))?["result"] as? [String: Any]
                    finished.leave()
                }
            }
            _ = try waitUntil(timeout: .seconds(60), "Autopilot should send a fix turn.") { FileManager.default.fileExists(atPath: turnActive.path) }
            if fromPill {
                try setPullRequestMode(nil, taskID: taskID)
                try openTask(named: "Autopilot link-only UI")
            }
            try whileHeld()
            _ = try runCLI(["task", "outcome", taskID, "completed"])
            try "Release the fixture turn.\n".write(to: turnRelease, atomically: true, encoding: .utf8)
            try assert(finished.wait(timeout: .now() + 60) == .success, "The autopilot pass finishes")
            _ = try waitUntil(timeout: .seconds(10), "The fix turn ends") { !FileManager.default.fileExists(atPath: turnActive.path) }
            if fromPill {
                try waitUntil(timeout: .seconds(30), "The Green mode pass finishes") {
                    try self.diagnosticEvents().contains {
                        $0["event"] as? String == "plugin.pull_request_mode.followed" && $0["taskID"] as? String == taskID
                            && $0["trigger"] as? String == "mode" && $0["action"] as? String == "fixed"
                    }
                }
            }
            if !fromPill {
                try assert(box.value?["action"] as? String == "fixed", "The direct pass fixes the pull request")
            }
        }

        // A merged link-only pull request is shown merged and left alone.
        try "head.finished=743\n743=merged\n".write(to: stateURL, atomically: true, encoding: .utf8)
        let mergedURL = "https://github.com/playhouse-test/autopilot/pull/743"
        let mergedTask = try unwrap(try runCLI(link + [mergedURL], extraEnvironment: ghEnvironment)["result"] as? [String: Any], "merged link")
        try assert((mergedTask["linkedPullRequests"] as? [[String: Any]])?.first?["isPullRequestMerged"] as? Bool == true, "It is recorded merged")
        try assert(try autopilot()["action"] as? String == "merged", "Autopilot leaves a merged pull request alone")
        try assert(try worktreesLinked(taskID).isEmpty, "A merged pull request is never checked out.")
        _ = try waitFor("task-header-pr-link-743", timeout: .seconds(10)) { $0.value == "merged" }
        try attach("A merged link-only pull request in the header", elementID: "task-header-pr-link-743")
        _ = try runCLI(["task", "pr", "unlink", taskID, "--url", mergedURL])

        // A fork's head branch is in another repository: autopilot doesn't check it out.
        try "head.fork-feature=742\n742.fork=true\n742.checks=failure\n".write(to: stateURL, atomically: true, encoding: .utf8)
        let forkURL = "https://github.com/playhouse-test/autopilot/pull/742"
        let forkTask = try unwrap(try runCLI(link + [forkURL], extraEnvironment: ghEnvironment)["result"] as? [String: Any], "fork link")
        try assert((forkTask["linkedPullRequests"] as? [[String: Any]])?.first?["isCrossRepository"] as? Bool == true, "It is recorded as a fork's")
        let stalled = try autopilot()
        try assert(stalled["action"] as? String == "stalled" && (stalled["reason"] as? String ?? "").contains("fork"), "\(stalled)")
        let stalledTask = try unwrap(try taskRecord(id: taskID), "stalled task")
        try assert(stalledTask["status"] as? String == "Waiting Response", "The task waits for the user")
        try assert(try worktreesLinked(taskID).isEmpty, "Nothing is checked out")
        try assert(((stalledTask["linkedPullRequests"] as? [[String: Any]])?.first?["autopilotProblem"] as? String ?? "").contains("fork"), "The problem is recorded on the pull request.")
        let forkStatus = try unwrap(try runCLI(["task", "pr", "status", taskID], extraEnvironment: ghEnvironment)["result"] as? [[String: Any]], "fork status")
        try assert((forkStatus.first?["problem"] as? String ?? "").contains("fork"), "The status reports the problem")
        try assert(clones().isEmpty, "A fork is never cloned")
        _ = try waitFor("task-status-message", timeout: .seconds(15)) { $0.label.contains("fork") }
        try attach("Autopilot stops at a fork's pull request and says why")
        try attach("The header's reason names the fork", elementID: "task-status-message")
        _ = try runCLI(["task", "pr", "unlink", taskID, "--url", forkURL])

        // A repository the clone can't reach stalls the same way, with GitHub's error.
        let clonedURL = "https://github.com/playhouse-test/autopilot/pull/741"
        let states = "head.pr-741=741\n741.checks=failure\n741.base=main\n741.remote=\(clonedRemote.path)\n"
        try states.write(to: stateURL, atomically: true, encoding: .utf8)
        try completeCurrentTaskWithFixtureAnswers(taskTitle: "Autopilot link-only UI")
        _ = try runCLI(link + [clonedURL], extraEnvironment: ghEnvironment)
        let headerLink741 = try waitFor("task-header-pr-link-741") { $0.label == "Pull request #741" }
        try assert(accessibleLabelOrValue(of: try waitFor("task-header-pr-repository-autopilot")) == "autopilot", "The header names the pull request's repository.")
        try assert(holdsLinked(try waitFor("task-header-pr-chip-autopilot"), headerLink741), "The number is linked inside the chip.")
        try attach("URL-linked pull request in the header")
        try attach("URL-linked PR chip in the header", elementID: "task-header-pr-chip-autopilot")
        try click(waitFor("back-to-board-button"))
        _ = try waitFor("task-pr-link-\(taskID)-741") { $0.label == "#741" }
        _ = try revealOnBoard("task-pr-mode-\(taskID)")
        try attach("URL-linked pull request and its mode picker on the card")
        try selectPullRequestMode("autopilot", taskID: taskID)
        _ = try waitUntil(timeout: .seconds(20), "Choosing Green follows the URL-linked pull request") {
            try self.taskRecord(id: taskID)?["status"] as? String == "Waiting Response"
        }
        try assert((try taskRecord(id: taskID)?["statusMessage"] as? String ?? "").contains("Could not resolve to a Repository"), "The task reports the clone error")
        try setPullRequestMode(nil, taskID: taskID)
        try openTask(named: "Autopilot link-only UI")
        try assert(try linkedNumbersLinked(taskID) == [741], "It stays linked by URL.")
        try assert(!FileManager.default.fileExists(atPath: suggestions.appendingPathComponent("autopilot").path), "Nothing was cloned")

        // With access, autopilot clones the repository into the suggestions folder and
        // checks out the pull request's existing branch before its fix turn.
        let cloneLine = "clone.playhouse-test/autopilot=\(clonedRemote.path)\n"
        try (states + cloneLine).write(to: stateURL, atomically: true, encoding: .utf8)
        try completeCurrentTaskWithFixtureAnswers(taskTitle: "Autopilot link-only UI")
        let clone = suggestions.appendingPathComponent("autopilot", isDirectory: true)
        var during: [String: Any] = [:]
        try heldAutopilotPass(fromPill: true) {
            during = try unwrap(try self.taskRecord(id: taskID), "task during the fix")
            try (states.replacingOccurrences(of: "741.checks=failure", with: "741.checks=pending") + cloneLine).write(to: stateURL, atomically: true, encoding: .utf8)
            let chip = try self.waitFor("conversation-repository-chip-autopilot", timeout: .seconds(15))
            _ = try self.waitFor("task-header-pr-link-741", timeout: .seconds(10)) { holdsLinked(chip, $0) }
            try self.attach("Autopilot checked out the link-only pull request and is fixing it")
            try self.attach("The cloned worktree's chip links the pull request", elementID: "conversation-repository-chip-autopilot")
        }
        try assert(FileManager.default.fileExists(atPath: clone.appendingPathComponent(".git").path), "The missing repository is cloned into the suggestions folder.")
        // The unreachable attempt before it is logged too, at the same destination.
        try assert(clones().map { $0[1] } == ["playhouse-test/autopilot", "playhouse-test/autopilot"], "\(clones())")
        try assert(clones().map { resolvedLinked($0[2]) } == Array(repeating: resolvedLinked(clone.path), count: 2), "\(clones())")
        try assert(during["status"] as? String == "In Progress", "The fix turn runs")
        try assert(((during["linkedPullRequests"] as? [[String: Any]]) ?? []).isEmpty, "The pull request moved onto the worktree.")
        let record = try unwrap((during["repositoryWorktrees"] as? [[String: Any]])?.first, "cloned worktree")
        try assert(resolvedLinked(record["repositoryPath"] as? String) == resolvedLinked(clone.path), "The worktree is of the clone")
        try assert(record["branch"] as? String == "pr-741" && record["pullRequestNumber"] as? Int == 741 && record["mergeTarget"] as? String == "main", "\(record)")
        let worktreePath = try unwrap(record["worktreePath"] as? String, "worktree path")
        try assert((during["workspaceRoots"] as? [String] ?? []).contains(worktreePath), "The worktree is a workspace root")
        let worktreeURL = URL(fileURLWithPath: worktreePath)
        try assert(try runGitOutput(worktreeURL, "branch", "--show-current") == "pr-741", "The existing branch is checked out, not a new one.")
        try assert(try runGitOutput(worktreeURL, "rev-parse", "HEAD") == (try runGitOutput(clonedRemote, "rev-parse", "refs/heads/pr-741")), "It is origin's head")
        try assert(try runGitOutput(worktreeURL, "rev-parse", "--abbrev-ref", "@{upstream}") == "origin/pr-741", "It tracks origin")
        let history = try unwrap(try runCLI(["conversation", "history", taskID])["result"] as? [String: Any], "history")
        let prompt = try unwrap((history["messages"] as? [[String: Any]])?.last(where: { $0["role"] as? String == "user" })?["text"] as? String, "fix prompt")
        try assert(prompt.hasPrefix("Playhouse autopilot:") && prompt.contains("#741"), prompt)

        // A repository already under the suggestions folder is found by its origin, not cloned,
        // and a green fork's pull request beside it stays linked by URL.
        try (states.replacingOccurrences(of: "741.checks=failure", with: "741=merged") + cloneLine
            + "head.pr-744=744\n744.checks=failure\n744.remote=\(localRemote.path)\nhead.fork-green=745\n745.fork=true\n745.checks=success\n").write(to: stateURL, atomically: true, encoding: .utf8)
        _ = try runCLI(link + ["https://github.com/playhouse-test/existing/pull/744"], extraEnvironment: ghEnvironment)
        _ = try runCLI(link + ["https://github.com/playhouse-test/autopilot/pull/745"], extraEnvironment: ghEnvironment)
        _ = try runCLI(["task", "pr", "status", taskID], extraEnvironment: ghEnvironment)
        // Beside the worktree's chip, each URL-linked pull request names its GitHub repository.
        let existingName = try waitFor("task-header-pr-repository-existing", timeout: .seconds(10))
        try assert(accessibleLabelOrValue(of: existingName) == "existing", "GitHub's name, not the local folder's: \(accessibleLabelOrValue(of: existingName))")
        try assert(accessibleLabelOrValue(of: try waitFor("task-header-pr-repository-autopilot")) == "autopilot", "The fork's pull request names its repository")
        for (repository, number) in [("existing", 744), ("autopilot", 745)] {
            try assert(holdsLinked(try waitFor("task-header-pr-chip-\(repository)"), try waitFor("task-header-pr-link-\(number)")), "Each repository's chip holds its own pull request: #\(number)")
        }
        _ = try waitFor("conversation-repository-chip-autopilot")
        try attach("Header with a worktree chip and URL-linked PR chips", elementID: "conversation-header")
        try click(waitFor("back-to-board-button"))
        // Two open URL-linked PRs and the merged one don't fit on the card: all three move into its list.
        let listButton = "task-pr-list-button-\(taskID)"
        let allButton = try waitFor(listButton, timeout: .seconds(20)) { $0.value == "all" }
        try assert(allButton.name == "3 PRs. Show pull requests", "The button counts every PR: \(allButton.name)")
        try assert(try query("task-pr-link-\(taskID)-741") == nil, "The merged PR leaves the card for the list.")
        _ = try revealOnBoard("task-pr-mode-\(taskID)")
        try attach("Mode picker stays visible beside the list of a merged worktree PR and open URL-linked PRs", elementID: "task-card-\(taskID)")
        try click(waitFor(listButton))
        _ = try waitFor("task-pr-link-\(taskID)-741", timeout: .seconds(10)) { $0.value == "merged" }
        let listedOrder = try [744, 745, 741].map { try waitFor("task-pr-link-\(taskID)-\($0)").top }
        try assert(listedOrder == listedOrder.sorted(), "The open URL-linked PRs come first, the merged one last: \(listedOrder)")
        try attach("The card's list: open URL-linked PRs above the merged one", elementID: "task-pr-list-\(taskID)")
        try keys("Escape")
        try waitForAbsence("task-pr-link-\(taskID)-741", timeout: .seconds(5))
        try openTask(named: "Autopilot link-only UI")
        try heldAutopilotPass {}
        try assert(clones().count == 2, "The repository found locally isn't cloned.")
        let second = try unwrap(try worktreesLinked(taskID).first { $0["pullRequestNumber"] as? Int == 744 }, "existing clone's worktree")
        try assert(resolvedLinked(second["repositoryPath"] as? String) == resolvedLinked(existing.path) && second["branch"] as? String == "pr-744", "\(second)")
        try assert(try linkedNumbersLinked(taskID) == [745], "The green fork's pull request stays linked by URL.")
    }

    // case-contract: test_pull_request_mode_follows_url_linked_pull_request_when_creation_fails | A worktree whose pull request can't be opened (its branch has no remote to publish to) doesn't stop Green or Merge from acting on a pull request the task already links by URL. Without such a link, choosing Merge in Review records the failed creation and follows nothing. With an open link-only pull request whose repository isn't checked out anywhere, choosing Merge still records the failed creation, then its pass clones the repository into the repository suggestions folder, adds a worktree on the pull request's existing head branch tracking origin, moves the pull request onto it and merges it once green; the task's own worktree keeps no pull request and the task stays in Review.
    func test_pull_request_mode_follows_url_linked_pull_request_when_creation_fails() throws {
        codexFixtureExecutable = try makeCodexFixture(emptyQuestions: false).path
        let ghEnvironment = try makeGitHubStateFixture(expectedNumbers: [])
        let stateURL = URL(fileURLWithPath: try unwrap(ghEnvironment["PLAYHOUSE_E2E_GH_STATE_PATH"], "gh state"))
        let detectLogURL = URL(fileURLWithPath: try unwrap(ghEnvironment["PLAYHOUSE_E2E_GH_DETECT_LOG"], "gh detect log"))
        let createLogURL = URL(fileURLWithPath: try unwrap(ghEnvironment["PLAYHOUSE_E2E_GH_CREATE_LOG"], "gh create log"))
        let suggestions = dataDirectory.appendingPathComponent("suggestions", isDirectory: true)
        try FileManager.default.createDirectory(at: suggestions, withIntermediateDirectories: true)
        let remote = try makeGitHubRemoteLinked("mode-link-remote", branches: ["pr-751"])
        try launchApp(defaultParent: suggestions.path, environmentOverrides: ghEnvironment)
        let created = try unwrap(try runCLI([
            "task", "create", "--title", "Merge URL-linked PR UI", "--prompt", "Fixture task description.", "--repo", fixture.primary.path,
            "--merge-target", "\(fixture.primary.path)=main",
        ])["result"] as? [String: Any], "created task")
        let taskID = try unwrap(created["id"] as? String, "task ID")
        func events(_ name: String, _ fields: [String: String] = [:]) -> [[String: Any]] {
            ((try? self.diagnosticEvents()) ?? []).filter { event in
                event["event"] as? String == name && event["taskID"] as? String == taskID
                    && fields.allSatisfy { event[$0.key] as? String == $0.value }
            }
        }
        try openTask(named: "Merge URL-linked PR UI")
        try completeCurrentTaskWithFixtureAnswers(taskTitle: "Merge URL-linked PR UI")
        let own = try unwrap(try worktreesLinked(taskID).first?["worktreePath"] as? String, "the task's own worktree")
        try click(waitFor("back-to-board-button"))
        try assert(try taskRecord(id: taskID)?["status"] as? String == "Review", "The task reaches Review")

        // With nothing linked, a pull request that couldn't be opened isn't followed.
        try selectPullRequestMode("merge", taskID: taskID)
        try waitUntil(timeout: .seconds(15), "Choosing Merge tries to open the task's pull request.") { !events("task.review.auto_pr.failed", ["trigger": "mode"]).isEmpty }
        try assert((events("task.review.auto_pr.failed", ["trigger": "mode"]).first?["error"] as? String ?? "").contains("no Git remote configured for publishing"), "The failure names the publish step")
        try assert(staysFalse(for: 2) { !events("plugin.pull_request_mode.follow", ["trigger": "mode"]).isEmpty }, "Nothing is followed while no pull request is linked.")
        try setPullRequestMode(nil, taskID: taskID)

        // An open pull request linked by URL alone, in a repository nothing has checked out.
        try "head.pr-751=751\n751=unmerged\n751.base=main\n751.remote=\(remote.path)\nclone.playhouse-test/mode-link=\(remote.path)\n"
            .write(to: stateURL, atomically: true, encoding: .utf8)
        _ = try runCLI(["task", "pr", "link", taskID, "--url", "https://github.com/playhouse-test/mode-link/pull/751"], extraEnvironment: ghEnvironment)
        _ = try waitFor("task-pr-link-\(taskID)-751", timeout: .seconds(10)) { $0.label == "#751" }
        _ = try revealOnBoard("task-pr-mode-\(taskID)")
        try attach("Review card with an unpublishable worktree and a URL-linked PR")
        try attach("URL-linked PR and mode picker before Merge", elementID: "task-card-\(taskID)")
        try selectPullRequestMode("merge", taskID: taskID)
        try waitUntil(timeout: .seconds(15), "The task's own pull request still can't be opened.") { events("task.review.auto_pr.failed", ["trigger": "mode"]).count == 2 }
        try waitUntil(timeout: .seconds(60), "Merge goes on to the URL-linked pull request.") { !events("plugin.pull_request_mode.followed", ["trigger": "mode"]).isEmpty }
        try assert(events("plugin.pull_request_mode.followed", ["trigger": "mode"]).last?["action"] as? String == "merged", "The Merge pass merges it")
        // Its only pull request merged, the card shows the merged checkmark in place of the link.
        _ = try waitFor("task-complete-merged-pr-\(taskID)", timeout: .seconds(20))
        try assert(try query("task-pr-link-\(taskID)-751") == nil, "The merged checkmark replaces the link")
        _ = try revealOnBoard("task-card-\(taskID)")
        try attach("Merge cloned, checked out and merged the URL-linked PR")
        try attach("Merged URL-linked PR completes the card", elementID: "task-card-\(taskID)")
        let createLog = (try? String(contentsOf: createLogURL, encoding: .utf8)) ?? ""
        try assert(createLog.contains("merged\t751\t"), createLog)
        try assert(!createLog.contains("created\t"), "The failed branch never reached gh pr create.")

        let clone = suggestions.appendingPathComponent("mode-link", isDirectory: true)
        try assert(FileManager.default.fileExists(atPath: clone.appendingPathComponent(".git").path), "The missing repository is cloned into the suggestions folder.")
        let cloned = ((try? String(contentsOf: detectLogURL, encoding: .utf8)) ?? "").components(separatedBy: "\n")
            .filter { $0.hasPrefix("clone\t") }.map { $0.components(separatedBy: "\t") }
        try assert(cloned.map { $0[1] } == ["playhouse-test/mode-link"] && cloned.map { resolvedLinked($0[2]) } == [resolvedLinked(clone.path)], "\(cloned)")
        try assert(try taskRecord(id: taskID)?["status"] as? String == "Review", "The task stays in Review")
        try assert(try linkedNumbersLinked(taskID) == [], "The pull request moved onto its new worktree.")
        let records = try worktreesLinked(taskID)
        try assert(records.first { $0["worktreePath"] as? String == own }?["pullRequestNumber"] as? Int == nil, "The task's own worktree keeps no pull request")
        let record = try unwrap(records.first { $0["pullRequestNumber"] as? Int == 751 }, "cloned worktree")
        try assert(resolvedLinked(record["repositoryPath"] as? String) == resolvedLinked(clone.path), "The worktree is of the clone")
        try assert(record["branch"] as? String == "pr-751" && record["mergeTarget"] as? String == "main" && record["isPullRequestMerged"] as? Bool == true, "\(record)")
        let worktreeURL = URL(fileURLWithPath: try unwrap(record["worktreePath"] as? String, "worktree path"))
        try assert(try runGitOutput(worktreeURL, "rev-parse", "--abbrev-ref", "@{upstream}") == "origin/pr-751", "It tracks origin")
        try assert(try runGitOutput(worktreeURL, "rev-parse", "HEAD") == (try runGitOutput(remote, "rev-parse", "refs/heads/pr-751")), "It is origin's head")
    }

    static let casesLinkedPullRequests: [String: LinuxUICase] = [
        "test_task_pr_link_by_url_without_worktree": { try $0.test_task_pr_link_by_url_without_worktree() },
        "test_task_pr_autopilot_checks_out_link_only_pull_request": { try $0.test_task_pr_autopilot_checks_out_link_only_pull_request() },
        "test_pull_request_mode_follows_url_linked_pull_request_when_creation_fails": { try $0.test_pull_request_mode_follows_url_linked_pull_request_when_creation_fails() },
    ]
}

/// The outer element's bounds hold the inner one's, within a point.
private func holdsLinked(_ outer: AccessibleElement, _ inner: AccessibleElement) -> Bool {
    inner.left >= outer.left - 1 && inner.top >= outer.top - 1
        && inner.left + inner.width <= outer.left + outer.width + 1 && inner.top + inner.height <= outer.top + outer.height + 1
}

/// The held autopilot pass's result, set from its background thread.
private final class LinkedResultBox: @unchecked Sendable {
    var value: [String: Any]?
}
