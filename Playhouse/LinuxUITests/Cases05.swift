import Foundation

// Linux ports of the cases in PlayhouseUITests/PlayhouseUITests+Cases05.swift.
extension LinuxUIFixture {
    // case-contract: test_task_lifecycle_rollout_clears_records_and_clean_worktrees | The one-time lifecycle rollout clears task records and clean managed worktrees, preserves branches, and retains dirty managed worktrees with a notice.
    func test_task_lifecycle_rollout_clears_records_and_clean_worktrees() throws {
        _ = try runCLI(["settings", "set-parent", fixture.parent.path])
        let clean = try runCLI(["task", "create", "--title", "Rollout clean", "--prompt", Self.fixtureTaskPrompt, "--repo", fixture.primary.path])
        let dirty = try runCLI(["task", "create", "--title", "Rollout dirty", "--prompt", Self.fixtureTaskPrompt, "--repo", fixture.secondary.path])
        codexFixtureExecutable = try makeCodexFixture(emptyQuestions: false).path
        let cleanTaskID = try unwrap((clean["result"] as? [String: Any])?["id"] as? String, "clean task ID")
        let dirtyTaskID = try unwrap((dirty["result"] as? [String: Any])?["id"] as? String, "dirty task ID")
        _ = try runCLI(["conversation", "send", cleanTaskID, "--message", "Materialize the clean worktree.", "--answer", "color=Blue", "--answer", "token=fixture-secret"])
        _ = try runCLI(["conversation", "send", dirtyTaskID, "--message", "Materialize the dirty worktree.", "--answer", "color=Blue", "--answer", "token=fixture-secret"])
        let cleanResult = try unwrap(try runCLI(["task", "get", cleanTaskID])["result"] as? [String: Any], "clean task")
        let dirtyResult = try unwrap(try runCLI(["task", "get", dirtyTaskID])["result"] as? [String: Any], "dirty task")
        let cleanRecord = try unwrap((cleanResult["repositoryWorktrees"] as? [[String: Any]])?.first, "clean worktree record")
        let dirtyRecord = try unwrap((dirtyResult["repositoryWorktrees"] as? [[String: Any]])?.first, "dirty worktree record")
        let cleanPath = try unwrap(cleanRecord["worktreePath"] as? String, "clean worktree path")
        let dirtyPath = try unwrap(dirtyRecord["worktreePath"] as? String, "dirty worktree path")
        let cleanBranch = try unwrap(cleanRecord["branch"] as? String, "clean branch")
        let dirtyBranch = try unwrap(dirtyRecord["branch"] as? String, "dirty branch")
        let retainedFile = URL(fileURLWithPath: dirtyPath).appendingPathComponent("playhouse-secondary.txt")
        try "Secondary baseline.\nKeep this worktree.\n".write(to: retainedFile, atomically: true, encoding: .utf8)
        try FileManager.default.removeItem(at: dataDirectory.appendingPathComponent("task-lifecycle-v2-reset"))

        try launchApp(defaultParent: fixture.parent.path)
        _ = try waitFor("task-lifecycle-reset-notice")
        _ = try waitFor("task-lifecycle-reset-title")
        let details = try waitFor("task-lifecycle-reset-details")
        try assert(accessibleLabelOrValue(of: details).contains(dirtyPath), "The notice names the retained dirty worktree: \(details)")
        try click(waitFor("dismiss-task-lifecycle-reset-notice"))
        try assert(try taskRecord(named: "Rollout clean") == nil, "The rollout clears the clean task record")
        try assert(try taskRecord(named: "Rollout dirty") == nil, "The rollout clears the dirty task record")
        try assert(!FileManager.default.fileExists(atPath: cleanPath), "The clean managed worktree is removed")
        try assert(try String(contentsOf: retainedFile, encoding: .utf8) == "Secondary baseline.\nKeep this worktree.\n", "The dirty worktree is retained")
        try runGit(fixture.primary, "show-ref", "--verify", "--quiet", "refs/heads/\(cleanBranch)")
        try runGit(fixture.secondary, "show-ref", "--verify", "--quiet", "refs/heads/\(dirtyBranch)")
        try attach("lifecycle-rollout-clears-tasks-and-reports-a-retained-dirty-worktree")
    }
    // case-contract: test_merged_task_renew_opens_fresh_worktree_and_new_pr | `task repository renew` starts follow-up Git work after a pull request merged. It is rejected while the repository has no linked pull request, while the linked pull request is unmerged, and while the merged worktree has uncommitted changes, leaving the task unchanged. A merged PR status read persists that it merged, and the next turn is told the merged branch is finished and to renew before Git changes. Renewing from inside the agent's turn retires the record with its merged PR to the task's past repositories, keeps the merged branch, removes the old worktree once that turn ends, and creates a fresh worktree on a new suffixed branch based on the merge target as just fetched from the remote, so it holds the merged commits even when the local target is stale. A new pull request then opens from the fresh worktree, and the card shows the merged PR in purple beside the new one; the task header links both, merged first, inside the repository's chip right of its name, though the merged one's worktree was removed; once the task is Done, the archive row lists both, and a pull request status read of the Done task, whose worktree was removed, lists only its recorded pull requests, the retired one marked past, without probing instead of failing. A Done task renews too: a follow-up to it returns it to In Progress before its turn starts, and `task repository renew` on a Done task does the same, each with a fresh worktree for every repository whose worktree was removed (a past link only for records that had a pull request); that turn's completed outcome moves it to Review, keeping both merged PRs on fresh reads. Removing the repository then keeps both merged pull requests listed with the task's past ones, and the task header shows both in one chip like a repository chip, the repository folder's name `primary` as text before their #N links.
    func test_merged_task_renew_opens_fresh_worktree_and_new_pr() throws {
        codexFixtureExecutable = try makeCodexFixture(emptyQuestions: false).path
        let ghEnvironment = try makeGitHubStateFixture(expectedNumbers: [])
        let stateURL = URL(fileURLWithPath: try unwrap(ghEnvironment["PLAYHOUSE_E2E_GH_STATE_PATH"], "gh state path"))
        let remoteRoot = dataDirectory.appendingPathComponent("renew-remotes", isDirectory: true)
        try assert(!FileManager.default.fileExists(atPath: remoteRoot.path), "Each case must start with an isolated remote.")
        try FileManager.default.createDirectory(at: remoteRoot, withIntermediateDirectories: true)
        try LinuxWorkspaceFixture.ownerContents.write(to: remoteRoot.appendingPathComponent(LinuxWorkspaceFixture.ownerMarker), atomically: true, encoding: .utf8)
        try assert(!(try runGitOutput(fixture.primary, "remote").split(whereSeparator: \.isNewline).contains("origin")), "The isolated source fixture must not already have an origin remote.")
        defer { try? runGit(fixture.primary, "remote", "remove", "origin") }
        let remote = remoteRoot.appendingPathComponent("primary.git", isDirectory: true)
        try FileManager.default.createDirectory(at: remote, withIntermediateDirectories: true)
        try runGit(remote, "init", "--bare")
        try runGit(fixture.primary, "remote", "add", "origin", remote.path)
        try runGit(fixture.primary, "push", "origin", "main")
        func prLinkValue(_ id: String) throws -> String? { try query(id)?.value }

        try launchApp(defaultParent: fixture.parent.path, environmentOverrides: ghEnvironment)
        let created = try unwrap(try runCLI([
            "task", "create", "--title", "Renew merged work UI", "--prompt", "Fixture task description.",
            "--repo", fixture.primary.path, "--merge-target", "\(fixture.primary.path)=main",
        ])["result"] as? [String: Any], "created task")
        let taskID = try unwrap(created["id"] as? String, "task ID")
        try openTask(named: "Renew merged work UI")
        try completeCurrentTaskWithFixtureAnswers(taskTitle: "Renew merged work UI")
        try click(waitFor("back-to-board-button"))
        let old = try unwrap((try taskRecord(id: taskID)?["repositoryWorktrees"] as? [[String: Any]])?.first, "worktree record")
        let oldBranch = try unwrap(old["branch"] as? String, "old branch")
        let oldWorktree = URL(fileURLWithPath: try unwrap(old["worktreePath"] as? String, "old worktree"))
        let renew = ["task", "repository", "renew", taskID, "--repo", fixture.primary.path]
        let noPullRequest = try runCLI(renew, expectedStatus: 1, extraEnvironment: ghEnvironment)
        try assert(((noPullRequest["error"] as? [String: Any])?["message"] as? String ?? "").contains("no merged pull request"), "Renew needs a linked PR: \(noPullRequest)")

        terminateApp()
        try seedTaskPullRequest(taskID: taskID, number: 123, url: "https://github.com/playhouse-test/fixture/pull/123")
        try "123=unmerged\n".write(to: stateURL, atomically: true, encoding: .utf8)
        try launchApp(defaultParent: fixture.parent.path, environmentOverrides: ghEnvironment)
        let unmerged = try runCLI(renew, expectedStatus: 1, extraEnvironment: ghEnvironment)
        try assert(((unmerged["error"] as? [String: Any])?["message"] as? String ?? "").contains("#123 isn't merged yet"), "Renew needs a merged PR: \(unmerged)")

        // GitHub merges the PR: the remote target gains the merged commit while the local target stays stale.
        let merger = remoteRoot.appendingPathComponent("merger", isDirectory: true)
        try runGit(remoteRoot, "clone", "--quiet", "--branch", "main", remote.path, merger.path)
        try "Merged pull request #123.\n".write(to: merger.appendingPathComponent("merged-on-github.txt"), atomically: true, encoding: .utf8)
        try runGit(merger, "add", "merged-on-github.txt")
        try runGit(merger, "-c", "user.name=Playhouse Test", "-c", "user.email=test@playhouse.invalid", "commit", "-m", "Merge pull request #123")
        try runGit(merger, "push", "origin", "HEAD:main")
        let mergedHead = try runGitOutput(merger, "rev-parse", "HEAD").trimmingCharacters(in: .whitespacesAndNewlines)
        try "123=merged\n".write(to: stateURL, atomically: true, encoding: .utf8)
        _ = try runCLI(["task", "pr", "status", taskID], extraEnvironment: ghEnvironment)
        try assert((try taskRecord(id: taskID)?["repositoryWorktrees"] as? [[String: Any]])?.first?["isPullRequestMerged"] as? Bool == true, "The status read persists that the PR merged")
        try openTask(named: "Renew merged work UI")
        var renewedRecord: [String: Any]?
        try completeCurrentTaskWithFixtureAnswers(taskTitle: "Renew merged work UI", prompt: "Can you follow up on the merged change?", whileTurnHeld: { [self] in
            // The agent renews from inside its own turn, as the instructions tell it to.
            try "uncommitted\n".write(to: oldWorktree.appendingPathComponent("left-behind.txt"), atomically: true, encoding: .utf8)
            let dirty = try runCLI(renew, expectedStatus: 1, extraEnvironment: ghEnvironment)
            try assert(((dirty["error"] as? [String: Any])?["message"] as? String ?? "").contains("uncommitted changes"), "A dirty worktree can't renew: \(dirty)")
            try FileManager.default.removeItem(at: oldWorktree.appendingPathComponent("left-behind.txt"))
            renewedRecord = try runCLI(renew, extraEnvironment: ghEnvironment)["result"] as? [String: Any]
            Thread.sleep(forTimeInterval: 0.5)
            try assert(FileManager.default.fileExists(atPath: oldWorktree.path), "The merged worktree stays while the turn that renewed it still runs.")
        })
        let history = try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: try unwrap(codexFixtureExecutable, "fixture") + ".history"))) as? [String: Any]
        // Later resumes carry the renewed mapping; the turn itself started with the merged guidance.
        let instructions = ((history?["threadResumeDeveloperInstructions"] as? [Any]) ?? []).compactMap { $0 as? String }
            .first { $0.contains("Merged pull requests:") } ?? ""
        let repositoryPath = try unwrap(old["repositoryPath"] as? String, "repository path")
        try assert(instructions.contains("Merged pull requests: #123 for \(repositoryPath) (branch \(oldBranch))"), "The next turn is told which PR merged.")
        try assert(instructions.contains("do not commit or push to it"), "The turn is told not to push to the merged branch")
        try assert(instructions.contains("task repository renew \(taskID) --repo <path>"), "The turn is told how to renew")
        try click(waitFor("back-to-board-button"))

        let renewed = try unwrap(renewedRecord, "renewed record")
        try assert(renewed["status"] as? String == "In Progress", "Renewing mid-turn leaves the running turn's status alone.")
        let fresh = try unwrap((renewed["repositoryWorktrees"] as? [[String: Any]])?.first, "fresh record")
        let freshBranch = try unwrap(fresh["branch"] as? String, "fresh branch")
        try assert(freshBranch != oldBranch, "The fresh worktree has a new branch")
        try assert(freshBranch.range(of: "^renew-merged-work-ui-[a-z0-9]{4}$", options: .regularExpression) != nil, "Unexpected fresh branch \(freshBranch)")
        try assert(fresh["branchFrom"] as? String == "origin/main", "The fresh branch starts from origin/main")
        let freshWorktree = URL(fileURLWithPath: try unwrap(fresh["worktreePath"] as? String, "fresh worktree"))
        try assert(try runGitOutput(freshWorktree, "rev-parse", "HEAD").trimmingCharacters(in: .whitespacesAndNewlines) == mergedHead, "The fresh worktree starts from the merge target as just fetched.")
        let past = try unwrap(renewed["pastRepositoryWorktrees"] as? [[String: Any]], "past records")
        try assert(past.compactMap { $0["pullRequestNumber"] as? Int } == [123], "The merged PR is retired to the past repositories")
        try assert(past.first?["branch"] as? String == oldBranch, "The past record keeps the merged branch")
        try waitUntil(timeout: .seconds(20), "The merged worktree is removed once the turn that renewed it ends.") { !FileManager.default.fileExists(atPath: oldWorktree.path) }
        try assert(!(try runGitOutput(fixture.primary, "branch", "--list", oldBranch).isEmpty), "Renewing keeps the merged branch.")

        let mergedLinkID = "task-pr-link-\(taskID)-123"
        _ = try waitFor(mergedLinkID, timeout: .seconds(10))
        try assert(try prLinkValue(mergedLinkID) == "merged", "The retired PR reads as merged (purple).")
        let createPRID = "task-create-pr-\(taskID)"
        _ = try waitFor(createPRID, timeout: .seconds(10))
        let createPRButton = try revealOnBoard(createPRID)
        try attach("renewed-task-keeps-the-merged-pr-beside-a-new-pr-action")
        try "Follow-up after the merge.\n".write(to: freshWorktree.appendingPathComponent("follow-up.txt"), atomically: true, encoding: .utf8)
        try click(createPRButton)
        _ = try waitFor("task-pr-link-\(taskID)-501", timeout: .seconds(30))
        try assert(try query(mergedLinkID) != nil, "The merged PR stays beside the new one.")
        try assert(try prLinkValue(mergedLinkID) == "merged", "The retired PR still reads as merged")
        let createLog = try String(contentsOfFile: try unwrap(ghEnvironment["PLAYHOUSE_E2E_GH_CREATE_LOG"], "gh create log"), encoding: .utf8)
        let createTargets = createLog.components(separatedBy: "\n").filter { $0.hasPrefix("create\t") }
            .compactMap { $0.split(separator: "\t", maxSplits: 2).dropFirst().first.map(String.init) }
        try assert(createTargets == [freshWorktree.resolvingSymlinksInPath().path], "The new PR opens from the fresh worktree: \(createTargets)")
        try attach("merged-pr-in-purple-beside-the-new-pr")
        // The task header links both in the repository's chip: the merged PR held a removed worktree, so it joins the fresh one's.
        try openTask(named: "Renew merged work UI")
        let headerMerged = try waitFor("task-header-pr-link-123", timeout: .seconds(10)) { $0.value == "merged" }
        let headerNew = try waitFor("task-header-pr-link-501", timeout: .seconds(10)) { $0.value == "open" }
        let renewedBadge = try waitFor("conversation-repository-badge-primary", timeout: .seconds(5))
        let renewedChip = try waitFor("conversation-repository-chip-primary", timeout: .seconds(5))
        try assert(headerMerged.left >= renewedBadge.left + renewedBadge.width - 1, "The PRs sit right of the repository name")
        try assert(headerMerged.left + headerMerged.width <= headerNew.left, "The merged PR comes first")
        for link in [headerMerged, headerNew] {
            try assert(link.left >= renewedChip.left - 1 && link.top >= renewedChip.top - 1
                       && link.left + link.width <= renewedChip.left + renewedChip.width + 1 && link.top + link.height <= renewedChip.top + renewedChip.height + 1,
                       "Both PRs sit in the repository's chip: \(renewedChip.bounds) \(link.bounds)")
        }
        try assertPullRequestNumberColor(headerMerged, state: "merged", name: "pr-link-123-merged-ink")
        try assertPullRequestNumberColor(headerNew, state: "open", name: "pr-link-501-open-ink")
        try attach("the-renewed-repository-chip-links-its-merged-and-new-prs", elementID: "conversation-repository-chip-primary")
        try click(waitFor("back-to-board-button"))

        try "123=merged\n501=merged\n".write(to: stateURL, atomically: true, encoding: .utf8)
        try assert((try runCLI(["task", "move", taskID, "Done"], extraEnvironment: ghEnvironment)["result"] as? [String: Any])?["status"] as? String == "Done", "The task moves to Done")
        try assert(!FileManager.default.fileExists(atPath: freshWorktree.path), "Done removes the fresh worktree")
        func listed(_ states: [[String: Any]]?) -> [String] {
            (states ?? []).map { "\($0["number"] as? Int ?? 0) merged=\($0["merged"] as? Bool ?? false) past=\($0["past"] as? Bool ?? false)" }
        }
        let recorded = ["501 merged=true past=false", "123 merged=true past=true"]
        let doneStates = try runCLI(["task", "pr", "status", taskID], extraEnvironment: ghEnvironment)["result"] as? [[String: Any]]
        try assert(listed(doneStates) == recorded, "A Done task whose worktree was removed lists only its recorded pull requests, the retired one marked past, without probing: \(listed(doneStates))")
        // A shared read may reuse the card's own probe from just before the move for a few seconds.
        try waitUntil(timeout: .seconds(10), "A shared status read of the Done task lists the same recorded pull requests.") {
            listed((try? runCLI(["task", "pr", "status", taskID, "--shared"], extraEnvironment: ghEnvironment))?["result"] as? [[String: Any]]) == recorded
        }
        try assert(try query("alert-title", containing: "Pull request operation failed") == nil, "A probe still running when the task moved to Done raises no alert.")
        try click(waitFor("done-archive-button"))
        let archiveRow = try waitFor("done-archive-task-\(taskID)", timeout: .seconds(10))
        let archivedMerged = try waitFor("done-archive-pr-link-\(taskID)-123", timeout: .seconds(10))
        let archivedNew = try waitFor("done-archive-pr-link-\(taskID)-501", timeout: .seconds(10))
        try assert(archivedMerged.left < archivedNew.left, "The earlier merged PR comes first.")
        try attach("done-archive-lists-the-merged-pr-beside-the-new-one")
        try click(archiveRow)
        _ = try waitFor("archived-conversation-follow-up-hint", timeout: .seconds(40))
        var reopenedRecord: [String: Any]?
        try completeCurrentTaskWithFixtureAnswers(taskTitle: "Renew merged work UI", prompt: "Please make one more change.", whileTurnHeld: { [self] in
            // The follow-up itself renewed the removed worktree before its turn started.
            reopenedRecord = try taskRecord(id: taskID)
            try assert(reopenedRecord?["status"] as? String == "In Progress", "A follow-up moves the Done task back to In Progress.")
        })
        try assert(try query("archived-conversation-follow-up-hint") == nil, "The reopened task is no longer archived.")
        try click(waitFor("back-to-board-button"))
        let reopened = try unwrap(reopenedRecord, "reopened record")
        try assert((reopened["pastRepositoryWorktrees"] as? [[String: Any]])?.compactMap { $0["pullRequestNumber"] as? Int } == [123, 501], "Both merged PRs are past links")
        try assertTaskVisible("Renew merged work UI", inColumn: "Review")
        _ = try waitFor("task-pr-link-\(taskID)-123", timeout: .seconds(10))
        _ = try waitFor("task-pr-link-\(taskID)-501", timeout: .seconds(10))
        try assert(try prLinkValue("task-pr-link-\(taskID)-123") == "merged", "The first PR reads merged")
        try assert(try prLinkValue("task-pr-link-\(taskID)-501") == "merged", "The second PR reads merged")
        try revealOnBoard("task-pr-link-\(taskID)-501")
        try attach("reopened-done-task-keeps-both-merged-prs")
        let persisted = try unwrap(try taskRecord(id: taskID), "persisted task")
        try assert(persisted["status"] as? String == "Review", "The reopening turn's completed outcome moves the task to Review, not back to Done.")
        try assert((persisted["pastRepositoryWorktrees"] as? [[String: Any]])?.compactMap { $0["pullRequestNumber"] as? Int } == [123, 501], "Both merged PRs persist")
        // With the repository removed, the header shows both merged pull requests in one chip,
        // alike a repository chip, named by the repository folder.
        let removed = try unwrap(try runCLI(["task", "repository", "remove", taskID, "--repo", fixture.primary.path])["result"] as? [String: Any], "removed repository")
        try assert((removed["repositoryWorktrees"] as? [Any])?.count == 0, "No worktree is left")
        try assert((removed["pastRepositoryWorktrees"] as? [[String: Any]])?.compactMap { $0["pullRequestNumber"] as? Int } == [123, 501], "Both merged PRs stay listed")
        try openTask(named: "Renew merged work UI")
        let unplacedChip = try waitFor("task-header-pr-chip-primary", timeout: .seconds(10))
        let name = accessibleLabelOrValue(of: try waitFor("task-header-pr-repository-primary"))
        try assert(name == "primary", "The chip names the repository folder: \(name)")
        let unplacedLinks = try [123, 501].map { number in try waitFor("task-header-pr-link-\(number)") { $0.value == "merged" } }
        for unplacedLink in unplacedLinks {
            try assert(unplacedLink.left >= unplacedChip.left - 1 && unplacedLink.right <= unplacedChip.right + 1
                       && unplacedLink.top >= unplacedChip.top - 1 && unplacedLink.bottom <= unplacedChip.bottom + 1,
                       "The repository's one chip holds both: \(unplacedChip.bounds) \(unplacedLink.bounds)")
        }
        try assert(unplacedLinks[0].right <= unplacedLinks[1].left + 1, "Merged first.")
        try assert(try query("conversation-repository-chip-primary") == nil, "The repository left the task.")
        try attach("merged-prs-of-a-removed-repository-in-the-header", elementID: "conversation-header")
        try click(waitFor("back-to-board-button"))

        // Reopening a multi-repository Done task renews every repository whose worktree was removed.
        let multi = try unwrap(try runCLI([
            "task", "create", "--title", "Renew both repositories UI", "--prompt", "Fixture task description.",
            "--repo", fixture.primary.path, "--repo", fixture.secondary.path,
        ])["result"] as? [String: Any], "multi task")
        let multiID = try unwrap(multi["id"] as? String, "multi task ID")
        try openTask(named: "Renew both repositories UI")
        try completeCurrentTaskWithFixtureAnswers(taskTitle: "Renew both repositories UI")
        try click(waitFor("back-to-board-button"))
        let before = try unwrap(try taskRecord(id: multiID)?["repositoryWorktrees"] as? [[String: Any]], "multi records")
        try assert((try runCLI(["task", "move", multiID, "Done"])["result"] as? [String: Any])?["status"] as? String == "Done", "The multi task moves to Done")
        let both = try unwrap(try runCLI(["task", "repository", "renew", multiID, "--repo", fixture.primary.path], extraEnvironment: ghEnvironment)["result"] as? [String: Any], "renewed multi task")
        try assert(both["status"] as? String == "In Progress", "Renewing a Done task returns it to In Progress")
        let after = try unwrap(both["repositoryWorktrees"] as? [[String: Any]], "renewed records")
        try assert(after.count == 2, "Both repositories are renewed")
        for (old, new) in zip(before, after) {
            try assert(new["repositoryPath"] as? String == old["repositoryPath"] as? String, "The repository order is kept")
            try assert(new["worktreePath"] as? String != old["worktreePath"] as? String, "Each repository gets a new worktree")
            try assert(FileManager.default.fileExists(atPath: try unwrap(new["worktreePath"] as? String, "new worktree")), "Each repository of the reopened task gets a fresh worktree.")
        }
        try assert((both["pastRepositoryWorktrees"] as? [[String: Any]])?.count == 0, "Records without a pull request leave no past link.")
        try assertTaskVisible("Renew both repositories UI", inColumn: "In Progress")
        try openTask(named: "Renew both repositories UI")
        try completeCurrentTaskWithFixtureAnswers(taskTitle: "Renew both repositories UI", prompt: "Change both repositories.")
        try click(waitFor("back-to-board-button"))
    }
    // case-contract: test_done_archive_displays_existing_pull_request_link | CLI/XPC creates PRs for two repositories, verifies the first PR persists when the second creation fails, retries only the missing repository, confirms each gh create call targets the corresponding repository worktree, and confirms both saved numbers on fresh reads. The UI labels active-card and Done-archive multi-repository creation actions PRs, clicks the active action, verifies the partial-success retry action, confirms the gh create calls target both repository worktrees and retry only the failed one, then shows exact PR numbers on the active task and Done archive, including four-digit values without grouping separators, each with a hit target at least 30 points wide and tall. Hovering the outer padded edge of each PR link triggers its feedback.
    func test_done_archive_displays_existing_pull_request_link() throws {
        codexFixtureExecutable = try makeCodexFixture(emptyQuestions: false).path
        // The fixture `gh` handles list/create and merged-state calls without GitHub sign-in.
        let ghEnvironment = try makeGitHubStateFixture(expectedNumbers: [])
        try launchApp(defaultParent: fixture.parent.path, environmentOverrides: ghEnvironment)
        let created = try unwrap(try runCLI(["task", "create", "--title", "Archived linked PR UI", "--prompt", "Fixture task description.", "--repo", fixture.primary.path, "--repo", fixture.secondary.path])["result"] as? [String: Any], "created task")
        let taskID = try unwrap(created["id"] as? String, "task ID")
        try openTask(named: "Archived linked PR UI")
        try completeCurrentTaskWithFixtureAnswers(taskTitle: "Archived linked PR UI")
        try click(waitFor("back-to-board-button"))
        try moveTaskToDone(taskID: taskID)
        try assert(try taskRecord(id: taskID)?["status"] as? String == "Done", "The task is Done")
        try click(waitFor("done-archive-button"))
        let archiveCreatePRButton = try waitFor("done-archive-create-pr-\(taskID)", timeout: .seconds(10))
        try assert(archiveCreatePRButton.label == "PRs. Create pull requests for each repository linked to this completed task", "The archive action's label: \(archiveCreatePRButton.label)")
        try attach("done-archive-labels-its-multi-repository-action-prs")
        try click(waitFor("close-done-archive-button"))
        try waitForAbsence("done-archive-panel", timeout: .seconds(5))

        let activeCreated = try unwrap(try runCLI([
            "task", "create", "--title", "Active linked PR UI", "--prompt", "Fixture task description.", "--repo", fixture.primary.path, "--repo", fixture.secondary.path,
        ])["result"] as? [String: Any], "active task")
        let activeTaskID = try unwrap(activeCreated["id"] as? String, "active task ID")
        // Manual, the default, kept explicit: this case drives the manual PR path.
        try setPullRequestMode("manual", taskID: activeTaskID)
        try openTask(named: "Active linked PR UI")
        try completeCurrentTaskWithFixtureAnswers(taskTitle: "Active linked PR UI")
        try click(waitFor("back-to-board-button"))
        try assert(try taskRecord(id: activeTaskID)?["status"] as? String == "Review", "The active task is in Review")
        terminateApp()
        try clearTaskProviderSession(taskID: activeTaskID)
        try launchApp(defaultParent: fixture.parent.path, environmentOverrides: ghEnvironment)
        let createPRID = "task-create-pr-\(activeTaskID)"
        let createPRButton = try waitFor(createPRID, timeout: .seconds(5))
        try assert(createPRButton.label == "PRs. Create pull requests for each repository linked to this task", "The card action's label: \(createPRButton.label)")
        try revealOnBoard(createPRID)
        try assertHoverEmphasis(for: createPRID)
        try attach("multi-repository-task-labels-its-action-prs")
        let records = try unwrap(try taskRecord(id: activeTaskID)?["repositoryWorktrees"] as? [[String: Any]], "worktree records")
        let remoteRoot = dataDirectory.appendingPathComponent("multi-pr-remotes", isDirectory: true)
        try assert(!FileManager.default.fileExists(atPath: remoteRoot.path), "Each case must start with isolated PR remotes.")
        try FileManager.default.createDirectory(at: remoteRoot, withIntermediateDirectories: true)
        try LinuxWorkspaceFixture.ownerContents.write(to: remoteRoot.appendingPathComponent(LinuxWorkspaceFixture.ownerMarker), atomically: true, encoding: .utf8)
        for repository in [fixture.primary, fixture.secondary] {
            try assert(!(try runGitOutput(repository, "remote").split(whereSeparator: \.isNewline).contains("origin")), "The isolated source fixture must not already have an origin remote.")
        }
        defer {
            for repository in [fixture.primary, fixture.secondary] {
                try? runGit(repository, "remote", "remove", "origin")
            }
        }
        for (index, record) in records.enumerated() {
            let remote = remoteRoot.appendingPathComponent("repository-\(index).git", isDirectory: true)
            try FileManager.default.createDirectory(at: remote, withIntermediateDirectories: true)
            try runGit(remote, "init", "--bare")
            let worktree = URL(fileURLWithPath: try unwrap(record["worktreePath"] as? String, "worktree path"))
            try runGit(worktree, "remote", "add", "origin", remote.path)
            try runGit(worktree, "push", "origin", "main")
            try "Repository \(index) task change.\n".write(to: worktree.appendingPathComponent("task-change.txt"), atomically: true, encoding: .utf8)
        }
        let failurePath = URL(fileURLWithPath: try unwrap(ghEnvironment["PLAYHOUSE_E2E_GH_CREATE_FAILURE_PATH"], "gh failure path"))
        try "2\n".write(to: failurePath, atomically: true, encoding: .utf8)
        try click(waitFor(createPRID))
        _ = try waitFor("alert", timeout: .seconds(30))
        try dismissAlert()
        let firstCreatedLink = try waitFor("task-pr-link-\(activeTaskID)-501", timeout: .seconds(10))
        try assert(firstCreatedLink.label == "#501", "The first PR reads #501: \(firstCreatedLink.label)")
        // Only the repository still without a PR is counted, so the retry reads as a single PR.
        let retryPRButton = try waitFor(createPRID, timeout: .seconds(10)) {
            $0.label == "PR. Create a pull request for the repository without a linked pull request"
        }
        try attach("task-shows-its-pr-and-retry-action-after-partial-creation")
        try "\n".write(to: failurePath, atomically: true, encoding: .utf8)
        try click(retryPRButton)
        let secondCreatedLink = try waitFor("task-pr-link-\(activeTaskID)-502", timeout: .seconds(30))
        try assert(secondCreatedLink.label == "#502", "The second PR reads #502: \(secondCreatedLink.label)")
        let createdTask = try unwrap(try taskRecord(id: activeTaskID), "created task")
        let createdRecords = try unwrap(createdTask["repositoryWorktrees"] as? [[String: Any]], "created records")
        try assert(createdRecords.compactMap { $0["pullRequestNumber"] as? Int } == [501, 502], "Both PR numbers persist")
        let createLog = try String(contentsOfFile: try unwrap(ghEnvironment["PLAYHOUSE_E2E_GH_CREATE_LOG"], "gh create log"), encoding: .utf8)
        try assert(createLog.components(separatedBy: "\n").filter { $0.hasPrefix("created\t") }.count == 2, "Two PRs were created")
        try assert(createLog.components(separatedBy: "\n").filter { $0.hasPrefix("failed\t") }.count == 1, "One create failed")
        let createTargets = createLog.components(separatedBy: "\n")
            .filter { $0.hasPrefix("create\t") || $0.hasPrefix("failed\t") }
            .compactMap { $0.split(separator: "\t", maxSplits: 2).dropFirst().first.map(String.init) }
        let expectedCreateTargets = try [records[0], records[1], records[1]].map {
            URL(fileURLWithPath: try unwrap($0["worktreePath"] as? String, "worktree path")).resolvingSymlinksInPath().path
        }
        try assert(createTargets == expectedCreateTargets, "The action should create one PR per repository and retry only the repository whose first create failed: \(createTargets)")
        try attach("task-shows-pr-numbers-for-both-repositories")

        terminateApp()
        let activePRURL = "https://github.com/playhouse-test/fixture/pull/1234"
        try seedTaskPullRequest(taskID: activeTaskID, number: 1234, url: activePRURL)
        let prURL = "https://github.com/playhouse-test/fixture/pull/1234"
        let secondPRURL = "https://github.com/playhouse-test/fixture/pull/1235"
        try seedTaskPullRequest(taskID: taskID, number: 1234, url: prURL)
        try seedTaskPullRequest(taskID: taskID, number: 1235, url: secondPRURL, repositoryIndex: 1)
        let persisted = try unwrap(try taskRecord(id: taskID), "persisted task")
        try assert(persisted["status"] as? String == "Done", "The archived task is Done")
        let record = try unwrap((persisted["repositoryWorktrees"] as? [[String: Any]])?.first, "first record")
        try assert(record["pullRequestNumber"] as? Int == 1234, "The seeded PR number persists")
        try assert(record["pullRequestURL"] as? String == prURL, "The seeded PR URL persists")
        try assert((persisted["repositoryWorktrees"] as? [[String: Any]])?.count == 2, "Both repositories persist")

        try launchApp(defaultParent: fixture.parent.path, environmentOverrides: ghEnvironment)
        let firstActiveLink = try waitFor("task-pr-link-\(activeTaskID)-1234", timeout: .seconds(10))
        let secondActiveLink = try waitFor("task-pr-link-\(activeTaskID)-502", timeout: .seconds(10))
        try assert(firstActiveLink.label == "#1234", "Four digits without grouping: \(firstActiveLink.label)")
        try assert(secondActiveLink.label == "#502", "The second card link reads #502: \(secondActiveLink.label)")
        try click(waitFor("done-archive-button"))
        _ = try waitFor("done-archive-task-\(taskID)", timeout: .seconds(10))
        let prLinkID = "done-archive-pr-link-\(taskID)-1234", secondPRLinkID = "done-archive-pr-link-\(taskID)-1235"
        let prLink = try waitFor(prLinkID, timeout: .seconds(10))
        let secondPRLink = try waitFor(secondPRLinkID, timeout: .seconds(10))
        try assert(prLink.label == "#1234", "The archive link reads #1234: \(prLink.label)")
        try assert(secondPRLink.label == "#1235", "The archive link reads #1235: \(secondPRLink.label)")
        for link in [prLink, secondPRLink] {
            try assert(link.width >= 30, "A Done archive PR link should have a comfortable horizontal hit target: \(link.bounds)")
            try assert(link.height >= 30, "A Done archive PR link should have a comfortable vertical hit target: \(link.bounds)")
        }
        // XCUITest's isHittable: each link reacts to the pointer at its own position rather than
        // the board under the archive, which hovering its padded edge shows.
        try assertHoverEmphasis(for: prLinkID)
        try assertHoverEmphasis(for: secondPRLinkID)
        try attach("done-archive-shows-the-linked-pull-request")
    }
    // case-contract: test_task_pr_create_skips_unchanged_repositories | PR creation opens a pull request only for repositories whose task branch has commits its merge target lacks: in a two-repository task where only the primary worktree changed, gh create runs once, against the primary worktree, the primary saves its PR number on a fresh read, and the unchanged secondary keeps no PR link instead of failing the whole operation with GitHub's no-commits error and is remembered as skipped at its branch head, so the card offers no further create action; a review sync with no change keeps the skip, and once the primary's pull request merges and the task moves to Done, the Done archive shows the primary's PR link and no create action either. A two-repository task whose every repository is unchanged is rejected with a message saying no repository has changes to open a pull request for, with no gh create call and no PR link saved, and both repositories are remembered as skipped. After the task changes one of them, the review sync clears only that repository's skip, the card's create action counts it alone as a single PR, and creating it opens exactly one more pull request, for that repository. A later change to the still-skipped repository beside that linked PR brings back a single create action for the repository without a linked pull request, and creating it with a given --title and --body opens that repository's pull request with that title and body and links it too. The UI shows the primary's PR link after clicking the PRs action and reports the all-unchanged message in the failure alert.
    func test_task_pr_create_skips_unchanged_repositories() throws {
        codexFixtureExecutable = try makeCodexFixture(emptyQuestions: false).path
        let ghEnvironment = try makeGitHubStateFixture(expectedNumbers: [])
        try launchApp(defaultParent: fixture.parent.path, environmentOverrides: ghEnvironment)
        var taskIDs: [String] = []
        for title in ["Skip unchanged UI", "Nothing to propose UI"] {
            let created = try unwrap(try runCLI([
                "task", "create", "--title", title, "--prompt", "Fixture task description.", "--repo", fixture.primary.path, "--repo", fixture.secondary.path,
                "--merge-target", "\(fixture.primary.path)=main", "--merge-target", "\(fixture.secondary.path)=main",
            ])["result"] as? [String: Any], "created task")
            let taskID = try unwrap(created["id"] as? String, "task ID")
            // Manual, the default, kept explicit: this case drives the manual PR path.
            try setPullRequestMode("manual", taskID: taskID)
            try openTask(named: title)
            try completeCurrentTaskWithFixtureAnswers(taskTitle: title)
            try click(waitFor("back-to-board-button"))
            try assert(try taskRecord(id: taskID)?["status"] as? String == "Review", "\(title) is in Review")
            taskIDs.append(taskID)
        }
        let taskID = taskIDs[0]
        let unchangedID = taskIDs[1]
        terminateApp()
        for id in taskIDs { try clearTaskProviderSession(taskID: id) }
        try launchApp(defaultParent: fixture.parent.path, environmentOverrides: ghEnvironment)

        let records = try unwrap(try taskRecord(id: taskID)?["repositoryWorktrees"] as? [[String: Any]], "worktree records")
        let remoteRoot = dataDirectory.appendingPathComponent("skip-unchanged-remotes", isDirectory: true)
        try assert(!FileManager.default.fileExists(atPath: remoteRoot.path), "Each case must start with isolated PR remotes.")
        try FileManager.default.createDirectory(at: remoteRoot, withIntermediateDirectories: true)
        try LinuxWorkspaceFixture.ownerContents.write(to: remoteRoot.appendingPathComponent(LinuxWorkspaceFixture.ownerMarker), atomically: true, encoding: .utf8)
        for repository in [fixture.primary, fixture.secondary] {
            try assert(!(try runGitOutput(repository, "remote").split(whereSeparator: \.isNewline).contains("origin")), "The isolated source fixture must not already have an origin remote.")
        }
        defer {
            for repository in [fixture.primary, fixture.secondary] {
                try? runGit(repository, "remote", "remove", "origin")
            }
        }
        // Remotes live in the source repositories' shared config, so the second task's worktrees see them too.
        for (index, record) in records.enumerated() {
            let remote = remoteRoot.appendingPathComponent("repository-\(index).git", isDirectory: true)
            try FileManager.default.createDirectory(at: remote, withIntermediateDirectories: true)
            try runGit(remote, "init", "--bare")
            let worktree = URL(fileURLWithPath: try unwrap(record["worktreePath"] as? String, "worktree path"))
            try runGit(worktree, "remote", "add", "origin", remote.path)
            try runGit(worktree, "push", "origin", "main")
        }
        let primaryWorktree = URL(fileURLWithPath: try unwrap(records[0]["worktreePath"] as? String, "primary worktree"), isDirectory: true)
        let secondaryWorktree = URL(fileURLWithPath: try unwrap(records[1]["worktreePath"] as? String, "secondary worktree"), isDirectory: true)
        try "Only the primary repository changed.\n".write(to: primaryWorktree.appendingPathComponent("task-change.txt"), atomically: true, encoding: .utf8)

        let createPRID = "task-create-pr-\(taskID)"
        _ = try waitFor(createPRID, timeout: .seconds(5))
        try click(revealOnBoard(createPRID))
        _ = try waitFor("task-pr-link-\(taskID)-501", timeout: .seconds(30))
        // The only repository without a PR is the unchanged one, so no create action remains.
        try waitForAbsence(createPRID, timeout: .seconds(30))
        try assert(try query("alert") == nil, "An unchanged repository must not fail the PR operation.")
        let createdRecords = try unwrap(try taskRecord(id: taskID)?["repositoryWorktrees"] as? [[String: Any]], "created records")
        try assert(createdRecords[0]["pullRequestNumber"] as? Int == 501, "The changed repository saves its PR")
        try assert(createdRecords[1]["pullRequestNumber"] == nil, "The unchanged repository must keep no PR link.")
        let secondaryHead = try runGitOutput(secondaryWorktree, "rev-parse", "HEAD")
        try assert(createdRecords[1]["pullRequestSkippedHead"] as? String == secondaryHead, "The unchanged repository must be remembered as skipped.")
        let createLogPath = try unwrap(ghEnvironment["PLAYHOUSE_E2E_GH_CREATE_LOG"], "gh create log")
        func createTargets() throws -> [String] {
            try String(contentsOfFile: createLogPath, encoding: .utf8).components(separatedBy: "\n")
                .filter { $0.hasPrefix("create\t") }
                .compactMap { $0.split(separator: "\t", maxSplits: 2).dropFirst().first.map(String.init) }
        }
        func normalized(_ url: URL) -> String { url.resolvingSymlinksInPath().path }
        try assert(try createTargets() == [normalized(primaryWorktree)], "gh create must run only for the changed repository.")
        try attach("only-the-changed-repository-gets-a-pull-request")

        // The review sync keeps the skip while the repository stays unchanged.
        try assert(try runCLI(["task", "pr", "sync", taskID], extraEnvironment: ghEnvironment)["ok"] as? Bool == true, "The review sync succeeds")
        try assert((try taskRecord(id: taskID)?["repositoryWorktrees"] as? [[String: Any]])?[1]["pullRequestSkippedHead"] as? String == secondaryHead, "The sync keeps the skip")
        Thread.sleep(forTimeInterval: 3)
        try assert(try query(createPRID) == nil, "A sync with no change must keep the create action hidden.")

        // The Done archive reads the same skip, so it offers no create action either.
        try "501=merged\n".write(toFile: try unwrap(ghEnvironment["PLAYHOUSE_E2E_GH_STATE_PATH"], "gh state path"), atomically: true, encoding: .utf8)
        try revealOnBoard("task-card-\(taskID)")
        try moveTaskToDone(taskID: taskID)
        try click(waitFor("done-archive-button"))
        _ = try waitFor("done-archive-pr-link-\(taskID)-501", timeout: .seconds(10))
        try assert(try query("done-archive-create-pr-\(taskID)") == nil, "The archive must not offer a pull request for the unchanged repository.")
        try attach("done-archive-offers-no-pr-for-the-unchanged-repository")
        // The open archive panel covers the Review column, so close it before using the board.
        try click(waitFor("close-done-archive-button"))
        try waitForAbsence("done-archive-list", timeout: .seconds(10))

        // A task whose every repository is unchanged explains why no pull request was opened.
        let unchangedPRID = "task-create-pr-\(unchangedID)"
        let unchangedButton = try waitFor(unchangedPRID, timeout: .seconds(10))
        try assert(unchangedButton.label == "PRs. Create pull requests for each repository linked to this task", "The all-unchanged task's action reads PRs: \(unchangedButton.label)")
        try click(revealOnBoard(unchangedPRID))
        _ = try waitFor("alert", timeout: .seconds(30))
        try waitUntil(timeout: .seconds(5), "The alert should say no repository has changes") {
            accessibleLabelOrValue(of: try query("alert-message")).contains("No repository in this task has changes")
        }
        try attach("a-task-with-no-changes-explains-why-no-pull-request-was-opened")
        try dismissAlert()
        let skipped = try unwrap(try taskRecord(id: unchangedID)?["repositoryWorktrees"] as? [[String: Any]], "skipped records")
        try assert(skipped.allSatisfy { $0["pullRequestNumber"] == nil }, "No PR link is saved")
        try assert(skipped.allSatisfy { ($0["pullRequestSkippedHead"] as? String)?.isEmpty == false }, "Both unchanged repositories must be remembered as skipped.")
        try assert(try createTargets().count == 1, "An all-unchanged task must not call gh create.")

        // Once the task changes one repository, the review sync offers that one a single PR.
        let laterWorktree = URL(fileURLWithPath: try unwrap(skipped[1]["worktreePath"] as? String, "later worktree"), isDirectory: true)
        try "The secondary repository changed later.\n".write(to: laterWorktree.appendingPathComponent("later-change.txt"), atomically: true, encoding: .utf8)
        try assert(try runCLI(["task", "pr", "sync", unchangedID], extraEnvironment: ghEnvironment)["ok"] as? Bool == true, "The review sync succeeds")
        let singleLabel = "PR. Create a pull request for each repository linked to this task"
        try waitUntil(timeout: .seconds(30), "Only the changed repository should count toward the PR action.") {
            try query(unchangedPRID)?.label == singleLabel
        }
        let reopened = try unwrap(try taskRecord(id: unchangedID)?["repositoryWorktrees"] as? [[String: Any]], "reopened records")
        try assert(reopened[0]["pullRequestSkippedHead"] as? String == skipped[0]["pullRequestSkippedHead"] as? String, "The still-unchanged repository stays skipped.")
        try assert(reopened[1]["pullRequestSkippedHead"] == nil, "A changed repository must await a pull request again.")
        try attach("a-later-change-to-one-skipped-repository-offers-a-single-pr")
        try click(revealOnBoard(unchangedPRID))
        _ = try waitFor("task-pr-link-\(unchangedID)-502", timeout: .seconds(30))
        try waitForAbsence(unchangedPRID, timeout: .seconds(30))
        try assert(try query("alert") == nil, "Creating the single PR raises no alert")
        try assert(try createTargets() == [normalized(primaryWorktree), normalized(laterWorktree)], "The later change must open exactly one more pull request, for the changed repository.")
        try attach("only-the-later-changed-repository-gets-the-new-pull-request")

        // Beside a linked PR, a later change to the still-skipped repository brings back a single PR action.
        let laterPrimaryWorktree = URL(fileURLWithPath: try unwrap(skipped[0]["worktreePath"] as? String, "later primary worktree"), isDirectory: true)
        try "The primary repository changed later.\n".write(to: laterPrimaryWorktree.appendingPathComponent("later-change.txt"), atomically: true, encoding: .utf8)
        try assert(try runCLI(["task", "pr", "sync", unchangedID], extraEnvironment: ghEnvironment)["ok"] as? Bool == true, "The review sync succeeds")
        let besideLink = try waitFor(unchangedPRID, timeout: .seconds(30))
        try assert(besideLink.label == "PR. Create a pull request for the repository without a linked pull request", "The action counts the one repository: \(besideLink.label)")
        try assert(try query("task-pr-link-\(unchangedID)-502") != nil, "The linked PR stays")
        try attach("a-later-change-beside-a-linked-pr-offers-a-single-pr")
        // Creating it with a given title and body opens the pull request with them.
        try assert(try runCLI([
            "task", "pr", "create", unchangedID, "--title", "Explain the later change", "--body", "Why the primary changed later.",
        ], extraEnvironment: ghEnvironment)["ok"] as? Bool == true, "The titled PR create succeeds")
        _ = try waitFor("task-pr-link-\(unchangedID)-503", timeout: .seconds(30))
        try waitForAbsence(unchangedPRID, timeout: .seconds(30))
        try assert(try createTargets() == [normalized(primaryWorktree), normalized(laterWorktree), normalized(laterPrimaryWorktree)], "Exactly three PRs were created")
        let lastCreate = try unwrap(try String(contentsOfFile: createLogPath, encoding: .utf8).components(separatedBy: "\n").last { $0.hasPrefix("create\t") }, "last create")
        try assert(lastCreate.contains("--title Explain the later change --body Why the primary changed later."), "A given title and body open the pull request: \(lastCreate)")
    }
    // case-contract: test_task_status_transitions_and_rejects_unknown_status | With both pairs populated, the board keeps Blocked above Backlog and Waiting Response above In Progress, washes only the Waiting Response column in its purple tint (its pixels read purple where the other columns read neutral), allows vertical scrolling to reach lower backlog tasks, leaves Review as its own column, hides empty status sections, removes Done from the columns, and rejects manual changes to Codex-owned task status; ⌘F reveals and focuses a prominent board search that filters task cards by title as text changes, while close restores all cards. Answering a question without an explicit completed outcome leaves the task in Waiting Response. Task card titles use slightly expanded letter spacing and line spacing. The board's columns stay clickable where they draw after a sideways scroll followed by a new card, without needing a window resize. The board's scroller stays hidden until the pointer is over the board, then shows at a subdued opacity while the pointer rests there, and hides again once the pointer leaves; holding its knob makes it clearly more opaque than the same knob hovered, and releasing returns it to the subdued opacity. Each board column is built from plugin atoms: the empty In Progress and Review columns show their empty state while the populated Backlog does not, and the Backlog's Add button opens a new task conversation. While the Backlog is still empty, its Add button sits inside its empty state and not in its header, holding still with no pulsing ring around it (its surroundings' pixels don't change over time); once the Backlog has a task, the Add button returns to the header row beside its count.
    func test_task_status_transitions_and_rejects_unknown_status() throws {
        let waitingFixture = codexFixture(named: "codex-fixture-status-transition-ui")
        try assert(FileManager.default.isExecutableFile(atPath: waitingFixture.path), "The status-transition fixture is missing")
        codexFixtureExecutable = waitingFixture.path
        try launchApp(defaultParent: fixture.parent.path)
        // The empty Backlog points at creating a task: its Add button sits in
        // its empty state rather than in its header, and holds still.
        let emptyBacklog = try waitFor("empty-state-backlog", timeout: .seconds(10))
        let addTask = try waitFor("add-backlog-task-button", timeout: .seconds(5))
        try assert(addTask.left >= emptyBacklog.left && addTask.right <= emptyBacklog.right && addTask.top >= emptyBacklog.top && addTask.bottom <= emptyBacklog.bottom,
                   "The empty Backlog's Add button \(addTask.bounds) sits in its empty state \(emptyBacklog.bounds).")
        try assert(addTask.top > (try waitFor("column-count-backlog")).bottom, "The empty Backlog's header has no Add button.")
        try assert(try queryAll("add-backlog-task-button").count == 1, "The empty Backlog has exactly one Add button.")
        // Its label is its help, so the New Task title shows only in its width.
        let titleWidth = try renderedTextWidth("New Task", size: 11, weight: "Semi-Bold")
        try assert(Double(addTask.width) > titleWidth + 12, "The empty state's Add button is wide enough for its icon and New Task title (\(addTask.width)).")
        try hover(waitFor("column-heading-backlog"))
        Thread.sleep(forTimeInterval: 0.5)
        // The ring around the button: a pulse would swell out into it.
        let ring = [addTask.left - 10, addTask.top - 10, addTask.width + 20, addTask.height + 20]
        var frames: [[Double]] = []
        for _ in 0..<5 {
            frames.append(try screenLuminance(ring))
            Thread.sleep(forTimeInterval: 0.23)
        }
        let emptyChange = zip(frames, frames.dropFirst()).map { largestLuminanceChange($0, $1) }.max() ?? 0
        try attach("empty-board-new-task-button-in-the-backlog-empty-state")
        try attach("empty-backlog-new-task-button-without-a-pulsing-ring", elementID: "empty-state-backlog")
        try assert(emptyChange < 0.03, "The empty Backlog's Add button should hold still, with no pulsing ring (change \(emptyChange)).")
        try createTaskFixture(title: "Status transitions", roots: [fixture.primary.path])
        try waitForAbsence("empty-state-backlog", timeout: .seconds(5))
        let headerAdd = try waitFor("add-backlog-task-button", timeout: .seconds(5))
        let backlogCount = try waitFor("column-count-backlog")
        try assert(abs(headerAdd.midY - backlogCount.midY) <= 4, "The Add button returns to the header beside the count: \(headerAdd.bounds) vs \(backlogCount.bounds)")
        try attach("board-with-a-task-backlog-add-button-back-in-the-header")
        try attachRegionScreenshot([try waitFor("column-heading-backlog"), headerAdd], named: "backlog-with-a-task-add-button-back-in-the-header")
        try createTaskFixture(title: "Searchable board card", roots: [fixture.alternate.path])
        let searchableID = try taskID(named: "Searchable board card")
        let titleElement = try waitFor("task-title-\(searchableID)", timeout: .seconds(5))
        let untrackedWidth = try renderedTextWidth("Searchable board card", size: 13, weight: "Semi-Bold")
        try assert(Double(titleElement.width) > untrackedWidth + 2, "The title's rendered width should reflect the added letter spacing: \(titleElement.width) vs \(untrackedWidth).")
        let wrappedTitle = "Task card title spacing increases between wrapped lines"
        try createTaskFixture(title: wrappedTitle, roots: [fixture.alternate.path])
        let wrappedTitleElement = try waitFor("task-title-\(try taskID(named: wrappedTitle))", timeout: .seconds(5))
        let wrappedTitleBaseline = try renderedTextHeight(wrappedTitle, size: 13, weight: "Semi-Bold", tracking: 0.35, width: wrappedTitleElement.width)
        try assert(Double(wrappedTitleElement.height) > wrappedTitleBaseline + 1, "Wrapped task titles should have visible spacing between lines: \(wrappedTitleElement.height) vs \(wrappedTitleBaseline).")
        try assert(try query("board-search-field") == nil, "Board search should stay hidden until requested.")
        try assert(try query("task-count") == nil, "The top bar should not show a task counter.")
        try assert(try query("board-search-button") == nil, "The top bar should not show a search button; search is keyboard-only.")
        let statusTaskID = try taskID(named: "Status transitions")
        try keys("ctrl+f")
        _ = try waitFor("board-search-field", timeout: .seconds(5))
        try assert(try waitFor("board-search-bar").bottom < (try waitFor("board-columns-scroll-view")).top, "Board search should sit above the task columns.")
        // Typed with no click first, so the shortcut itself must have focused the field.
        try type("Searchable")
        _ = try waitFor("task-card-\(searchableID)", timeout: .seconds(5))
        try waitForAbsence("task-card-\(statusTaskID)", timeout: .seconds(5))
        try click(waitFor("close-board-search-button"))
        try waitForAbsence("board-search-field")
        _ = try waitFor("task-card-\(statusTaskID)")
        _ = try waitFor("task-card-\(searchableID)")
        let columns = ["backlog", "in-progress", "review"]
        for column in columns { try assert(try query("column-heading-\(column)") != nil, "Missing \(column) board column.") }
        try assert(try query("column-heading-done") == nil, "Done tasks should live in the archive, not a board column.")
        try assert(try query("column-heading-waiting-response") == nil, "Waiting Response should be hidden when no tasks are waiting.")
        var inProgressColumn = try waitFor("column-in-progress")
        var reviewColumn = try waitFor("column-review")
        let boardViewport = try waitFor("board-columns-scroll-view")
        try assert(inProgressColumn.right < reviewColumn.left, "Review should remain a separate column after the stacked pair.")
        try assert(inProgressColumn.bottom <= boardViewport.bottom, "In Progress should fit inside the visible board area.")
        try assert(reviewColumn.bottom <= boardViewport.bottom, "Review should fit inside the visible board area.")
        try assert(try query("column-heading-blocked") == nil, "The blocked section should be hidden when no tasks are blocked.")
        try assert(try query("blocked-waiting-indicator") == nil, "No blocked/waiting indicator without such tasks")
        try assert(try query("column-heading-ready") == nil, "No Ready column")
        try assert(try query("empty-state-in-progress") != nil, "An empty column shows its empty state.")
        try assert(try query("empty-state-review") != nil, "An empty Review column shows its empty state.")
        try assert(try query("empty-state-backlog") == nil, "A column with tasks has no empty state.")
        try assert(try queryAll("add-backlog-task-button").count == 1, "Only the Backlog column has an Add button.")
        try assertTaskVisible("Status transitions", inColumn: "Backlog")

        try assertCLIError(try runCLI(["task", "move", statusTaskID, "Unknown"], expectedStatus: 2), code: "invalid_argument")
        for status in ["In Progress", "Blocked", "Waiting Response", "Review", "Done", "Backlog"] {
            try assertCLIError(try runCLI(["task", "move", statusTaskID, status], expectedStatus: 2), code: "invalid_argument")
        }
        try assert(try taskRecord(named: "Status transitions")?["status"] as? String == "Backlog", "Rejected moves keep Backlog")
        try assertTaskVisible("Status transitions", inColumn: "Backlog")

        let blockedTask = try runCLI(["task", "create", "--title", "Blocked layout", "--prompt", "Fixture task description.", "--root", fixture.secondary.path])
        let blockedTaskID = try unwrap((blockedTask["result"] as? [String: Any])?["id"] as? String, "blocked task ID")
        let emptyFixture = try makeCodexFixture(emptyQuestions: true)
        try assertCLIError(
            try runCLI(["conversation", "send", blockedTaskID, "--message", "Please ask your questions."], expectedStatus: 1,
                       extraEnvironment: ["PLAYHOUSE_E2E_CODEX_EXECUTABLE": emptyFixture.path]),
            code: "operation_failed")
        try assert(try taskRecord(id: blockedTaskID)?["status"] as? String == "Blocked", "The failed turn blocks the task")

        try createTaskFixture(title: "In Progress layout", roots: [fixture.alternate.path])
        let activeTaskID = try taskID(named: "In Progress layout")
        let activeExecutable = codexFixture(named: "codex-fixture-progress-hold-release")
        try assert(FileManager.default.isExecutableFile(atPath: activeExecutable.path), "The progress hold fixture is missing")
        let activeMarker = URL(fileURLWithPath: activeExecutable.path + ".turn-active")
        let releaseMarker = URL(fileURLWithPath: activeExecutable.path + ".turn-release")
        try? FileManager.default.removeItem(at: activeMarker)
        try? FileManager.default.removeItem(at: releaseMarker)
        // The board and question assertions can take several minutes when Docker is busy.
        // Allow up to 12 minutes and write the separate release marker when the case is ready.
        let holdRelease = URL(fileURLWithPath: activeExecutable.path + ".hold-release")
        try "720\n".write(to: holdRelease, atomically: true, encoding: .utf8)
        let activeTurn = try startCLIProcess(["conversation", "send", activeTaskID, "--message", "Work on this task."],
                                             extraEnvironment: ["PLAYHOUSE_E2E_CODEX_EXECUTABLE": activeExecutable.path])
        defer {
            if activeTurn.process.isRunning {
                try? "Release the active turn.\n".write(to: releaseMarker, atomically: true, encoding: .utf8)
                activeTurn.process.waitUntilExit()
            }
            try? FileManager.default.removeItem(at: activeMarker)
            try? FileManager.default.removeItem(at: releaseMarker)
            try? FileManager.default.removeItem(at: holdRelease)
        }
        try waitUntil(timeout: .seconds(10), "The fixture holds the In Progress turn") { FileManager.default.fileExists(atPath: activeMarker.path) }
        try assert(try taskRecord(id: activeTaskID)?["status"] as? String == "In Progress", "The held task is In Progress")

        try createTaskFixture(title: "Waiting layout", roots: [fixture.secondary.path])
        let waitingTaskID = try taskID(named: "Waiting layout")
        try openTask(named: "Waiting layout")
        try setPlanMode(true)
        try click(waitFor("message-composer"))
        try type("Please share your plan.")
        try click(waitFor("send-message-button") { $0.enabled })
        // macOS allows 10 s; see test_waiting_response_task_moves_to_review_manually for why the
        // question shows later on Linux.
        _ = try waitFor("ai-question-form-title", timeout: .seconds(40))
        try assert(try taskRecord(id: waitingTaskID)?["status"] as? String == "Waiting Response", "The question waits for a response")
        try click(waitFor("back-to-board-button"))
        _ = try waitFor("board-title", timeout: .seconds(5))

        try assertTaskVisible("Blocked layout", inColumn: "Blocked")
        try assertTaskVisible("Status transitions", inColumn: "Backlog")
        try assertTaskVisible("Waiting layout", inColumn: "Waiting Response")
        try assertTaskVisible("In Progress layout", inColumn: "In Progress")
        try assert(try query("column-heading-blocked") != nil, "Blocked shows with a blocked task")
        try assert(try query("column-heading-waiting-response") != nil, "Waiting Response shows with a waiting task")
        try assert(try query("blocked-waiting-indicator") != nil, "The blocked/waiting indicator shows")
        let blockedColumn = try waitFor("column-blocked")
        var backlogColumn = try waitFor("column-backlog")
        let waitingResponseColumn = try waitFor("column-waiting-response")
        inProgressColumn = try waitFor("column-in-progress")
        reviewColumn = try waitFor("column-review")
        let waitingResponseTint = try columnPurpleness("column-waiting-response", visibleIn: boardViewport)
        // Review runs past the viewport's right edge; these columns' tops are in view.
        for key in ["blocked", "backlog", "in-progress"] {
            let neutral = try columnPurpleness("column-\(key)", visibleIn: boardViewport)
            try assert(waitingResponseTint > neutral + 0.012, "Only the Waiting Response column is washed purple, not \(key) (\(waitingResponseTint) vs \(neutral)).")
        }
        try assert(blockedColumn.bottom < backlogColumn.top, "Blocked should remain stacked above Backlog.")
        try assert(waitingResponseColumn.bottom < inProgressColumn.top, "Waiting Response should remain stacked above In Progress.")
        for topColumn in [blockedColumn, waitingResponseColumn] {
            try assert(topColumn.top >= boardViewport.top, "\(topColumn.id ?? "") starts inside the board")
        }
        // Lower backlog tasks are reached by scrolling the board; each column starts in view.
        for bottomColumn in [backlogColumn, inProgressColumn, reviewColumn] {
            try assert(bottomColumn.top < boardViewport.bottom, "\(bottomColumn.id ?? "") starts in view")
        }
        try assert(inProgressColumn.right < reviewColumn.left, "Review should remain a separate column after the stacked pair.")
        try assert(try query("column-heading-done") == nil, "Done tasks should remain outside the board columns.")
        try assert(try taskRecord(id: activeTaskID)?["status"] as? String == "In Progress", "The held task stays In Progress")
        try attach("blocked-and-waiting-response-stacks-fit-with-their-active-columns-and-review")

        try rightClick(waitFor("task-card-\(blockedTaskID)"))
        _ = try waitFor("rename-task-menu-item", timeout: .seconds(5))
        try assert(try query("delete-task-menu-item") != nil, "Stacked columns should retain full task-card actions.")
        try keys("Escape")
        try waitForAbsence("rename-task-menu-item")

        try openTask(named: "Waiting layout")
        _ = try waitFor("ai-question-form-title", timeout: .seconds(5))
        try selectQuestionOption("Blue")
        try typeIntoField("ai-question-answer-token", text: "fixture-secret")
        try click(waitFor("submit-ai-answers-button") { $0.enabled })
        // macOS allows 10 s; the answered turn re-lays out the open transcript here.
        _ = try waitFor("assistant-message-*", containing: "Answers received: Blue / fixture-secret.", timeout: .seconds(45))
        try assert(try taskRecord(id: waitingTaskID)?["status"] as? String == "Waiting Response", "An answer without a completed outcome stays in Waiting Response")
        try click(waitFor("back-to-board-button"))
        _ = try waitFor("board-title", timeout: .seconds(5))
        try assertTaskVisible("Waiting layout", inColumn: "Waiting Response")

        // This task exists for board layout, so it settles explicitly rather than
        // depending on the status-nudge fallback that other cases own.
        try assert((try runCLI(["task", "outcome", activeTaskID, "waiting-response"])["result"] as? [String: Any])?["outcome"] as? String == "waiting-response",
                   "The layout task reports waiting-response")
        try "Release the active turn.\n".write(to: releaseMarker, atomically: true, encoding: .utf8)
        try waitUntil(timeout: .seconds(30), "The In Progress fixture conversation should finish once released.") { !activeTurn.process.isRunning }
        let activeResponse = try finishCLIProcess(activeTurn)
        try assert(activeResponse["ok"] as? Bool == true, "The In Progress fixture turn should complete: \(activeResponse)")
        try assert(try taskRecord(id: activeTaskID)?["status"] as? String == "Waiting Response", "The released task waits for a response")
        try assertTaskVisible("In Progress layout", inColumn: "Waiting Response")

        for index in 1...16 {
            try createTaskFixture(title: "Backlog scroll \(index)", roots: [fixture.primary.path])
        }
        let boardWindowFrame = try windowBounds()
        // Match XCUITest's isHittable by clipping the AT-SPI viewport to the window.
        func inView(_ id: String) throws -> Bool {
            guard let card = try query(id), let viewport = try query("board-columns-scroll-view") else { return false }
            let visibleLeft = max(viewport.left, boardWindowFrame[0])
            let visibleRight = min(viewport.right, boardWindowFrame[0] + boardWindowFrame[2])
            let visibleTop = max(viewport.top, boardWindowFrame[1])
            let visibleBottom = min(viewport.bottom, boardWindowFrame[1] + boardWindowFrame[3])
            return card.midY >= visibleTop && card.midY < visibleBottom && card.midX >= visibleLeft && card.midX < visibleRight
        }
        let lowestTaskID = "task-card-\(try taskID(named: "Backlog scroll 1"))"
        let newestTaskID = "task-card-\(try taskID(named: "Backlog scroll 16"))"
        _ = try waitForStableFrame(newestTaskID)
        try scroll(over: boardViewport, clicks: -30)
        try waitUntil(timeout: .seconds(5), "The backlog should begin at the top with its last card below the viewport.") {
            try inView(newestTaskID) && !inView(lowestTaskID)
        }
        for _ in 0..<20 {
            guard !(try inView(lowestTaskID)) else { break }
            try scroll(over: boardViewport, clicks: 3)
            Thread.sleep(forTimeInterval: 0.2)
        }
        try waitUntil(timeout: .seconds(10), "Vertical board scrolling should make lower backlog tasks reachable.") { try inView(lowestTaskID) }

        // Reach the bottom, then reverse a single detent without clicking or moving focus.
        try scroll(over: boardViewport, clicks: 12)
        let lowestAtEdge = try waitForStableFrame(lowestTaskID)
        try scroll(over: boardViewport, clicks: -1)
        try waitUntil(timeout: .seconds(5), "The first reverse wheel input should move the board away from its edge.") {
            guard let lowest = try query(lowestTaskID) else { return false }
            return lowest.midY > lowestAtEdge.midY + 4
        }

        // When the scroll view centered narrower content itself, a sideways scroll nudge
        // followed by a content-height change left hit testing flush left while the columns
        // still drew centered, so clicks missed every card and button until the window was
        // resized. The board now places its columns itself; this guards that they stay put.
        // The newest card lands at the top, so start there; any later vertical scroll would
        // re-sync the stale geometry and hide the regression.
        for _ in 0..<20 {
            guard !(try inView(newestTaskID)) else { break }
            try scroll(over: boardViewport, clicks: -3)
            Thread.sleep(forTimeInterval: 0.2)
        }
        try waitUntil(timeout: .seconds(10), "Scrolling up should return to the top of the backlog.") { try inView(newestTaskID) }
        let mainWindow = try windowBounds()
        backlogColumn = try waitFor("column-backlog")
        let drawnBacklogMinX = backlogColumn.left
        try assert(drawnBacklogMinX - mainWindow[0] > 40, "The columns should sit right of the sidebar: backlog=\(backlogColumn.bounds), window=\(mainWindow).")
        // A sideways wheel nudge one way and back (X buttons 6 and 7).
        _ = try command("/usr/bin/xdotool", ["mousemove", "--sync", String(boardViewport.midX), String(boardViewport.midY), "click", "--repeat", "2", "--delay", "40", "6"])
        _ = try command("/usr/bin/xdotool", ["click", "--repeat", "2", "--delay", "40", "7"])
        try createTaskFixture(title: "Backlog after nudge", roots: [fixture.primary.path])
        let nudgedID = "task-card-\(try taskID(named: "Backlog after nudge"))"
        try waitUntil(timeout: .seconds(10), "The new backlog card should appear at the top of the column.") { try inView(nudgedID) }
        try waitUntil(timeout: .seconds(3), "A sideways nudge and a new card should not move the board's hit-test layout away from where it draws.") {
            guard let backlog = try query("column-backlog") else { return false }
            return abs(backlog.left - drawnBacklogMinX) <= 4
        }
        try attach("board-after-a-sideways-nudge-and-a-new-card-columns-stay-where-they-draw")
        // Click near the card's drawn trailing edge, derived from the layout before the nudge
        // rather than its current accessibility frame, so a stale hit-test layout
        // (shifted toward the leading edge) would miss the card.
        let nudgedTask = try waitFor(nudgedID)
        let cardTrailingInset = nudgedTask.right - (try waitFor("column-backlog")).left
        _ = try command("/usr/bin/xdotool", ["mousemove", "--sync", String(drawnBacklogMinX + cardTrailingInset - 12), String(nudgedTask.midY), "click", "1"])
        _ = try waitFor("task-view-title", timeout: .seconds(40))
        try click(waitFor("back-to-board-button"))
        _ = try waitFor("board-title", timeout: .seconds(5))
        // Last, since holding the scroller's knob scrolls the board, which the click above must not see.
        let boardTitle = try waitFor("board-title")
        let strip = try assertScrollerRevealsOnlyOnHover("board-columns-scroll-view", elsewhere: boardTitle, named: "board")
        // Holding the knob raises it to full opacity, and releasing it returns it to the subdued
        // opacity. The knob is compared with itself hovered but not held, after the drag, where
        // every capture shares the same scroll offset.
        let viewport = try waitFor("board-columns-scroll-view")
        try hover(viewport)
        waitForAppToSettle()
        Thread.sleep(forTimeInterval: 1)
        let knob = try scrollerKnob(strip: strip)
        _ = try command("/usr/bin/xdotool", ["mousemove", "--sync", String(knob.0), String(knob.1)])
        Thread.sleep(forTimeInterval: 1)
        // Dragging the knob scrolls the board, which holds the main thread (and the next frame) for
        // seconds on Linux, so the held knob is read once the app settles with the button still down.
        _ = try command("/usr/bin/xdotool", ["mousedown", "1"])
        Thread.sleep(forTimeInterval: 0.3)
        for step in 1...16 {
            _ = try command("/usr/bin/xdotool", ["mousemove", "--sync", String(knob.0), String(knob.1 + 40 * step / 16)])
            Thread.sleep(forTimeInterval: 0.03)
        }
        waitForAppToSettle()
        Thread.sleep(forTimeInterval: 1)
        let held = try screenLuminance(strip)
        try attach("board-scroller-knob-held-fully-opaque")
        try attach("board-scroller-knob-held-fully-opaque-close-up", elementID: "board-columns-scroll-view")
        _ = try command("/usr/bin/xdotool", ["mousemove", "--sync", String(knob.0 + 1), String(knob.1 + 40)])
        Thread.sleep(forTimeInterval: 0.1)
        _ = try command("/usr/bin/xdotool", ["mouseup", "1"])
        waitForAppToSettle()
        Thread.sleep(forTimeInterval: 1)
        let released = try screenLuminance(strip)
        // Found while the pointer still rests on it: the knob is read from the screen, and it
        // isn't drawn once the pointer leaves.
        let knobAfterDrag = try scrollerKnob(strip: strip)
        try hover(boardTitle)
        waitForAppToSettle()
        Thread.sleep(forTimeInterval: 2)
        let hiddenAfterDrag = try screenLuminance(strip)
        _ = try command("/usr/bin/xdotool", ["mousemove", "--sync", String(knobAfterDrag.0), String(knobAfterDrag.1)])
        waitForAppToSettle()
        Thread.sleep(forTimeInterval: 2)
        let knobHovered = try screenLuminance(strip)
        try attach("board-scroller-knob-hovered-but-not-held-subdued")
        try attach("board-scroller-knob-hovered-but-not-held-subdued-close-up", elementID: "board-columns-scroll-view")
        let heldChange = largestLuminanceChange(hiddenAfterDrag, held)
        let knobHoveredChange = largestLuminanceChange(hiddenAfterDrag, knobHovered)
        try assert(knobHoveredChange > 0.06, "Hovering the knob should show the scroller (change \(knobHoveredChange)).")
        try assert(heldChange > knobHoveredChange * 1.5, "A held knob should be clearly more opaque than the same knob hovered (held \(heldChange), hovered \(knobHoveredChange)).")
        let releaseChange = largestLuminanceChange(knobHovered, released)
        try assert(releaseChange < 0.05, "Releasing the knob should return it to the subdued opacity (change \(releaseChange)).")
        for _ in 0..<20 {
            guard !(try inView("add-backlog-task-button")) else { break }
            try scroll(over: try waitFor("board-columns-scroll-view"), clicks: -3)
            Thread.sleep(forTimeInterval: 0.2)
        }
        try click(waitFor("add-backlog-task-button"))
        _ = try waitFor("empty-conversation", timeout: .seconds(10))
    }
}

extension LinuxUIFixture {
    static let cases05: [String: LinuxUICase] = [
        "test_task_status_transitions_and_rejects_unknown_status": { try $0.test_task_status_transitions_and_rejects_unknown_status() },
        "test_task_pr_create_skips_unchanged_repositories": { try $0.test_task_pr_create_skips_unchanged_repositories() },
        "test_done_archive_displays_existing_pull_request_link": { try $0.test_done_archive_displays_existing_pull_request_link() },
        "test_merged_task_renew_opens_fresh_worktree_and_new_pr": { try $0.test_merged_task_renew_opens_fresh_worktree_and_new_pr() },
        "test_task_lifecycle_rollout_clears_records_and_clean_worktrees": { try $0.test_task_lifecycle_rollout_clears_records_and_clean_worktrees() },
    ]
}

extension LinuxUIFixture {
    /// The luminance of screen pixels in `region` (x, y, width, height), every other row, as the
    /// macOS `luminance(in:of:)` samples a screenshot.
    func screenLuminance(_ region: [Int]) throws -> [Double] {
        try luminanceSamples(nil, region)
    }

    private func luminanceSamples(_ capture: URL?, _ region: [Int]) throws -> [Double] {
        let script = """
            import sys, json
            from PIL import Image, ImageGrab
            x, y, w, h = map(int, sys.argv[2:6])
            image = (Image.open(sys.argv[1]) if sys.argv[1] else ImageGrab.grab()).convert('RGB')
            samples = []
            for yy in range(y + 1, y + h - 1, 2):
                for xx in range(x + 1, x + w - 1):
                    r, g, b = image.getpixel((xx, yy))
                    samples.append((0.299 * r + 0.587 * g + 0.114 * b) / 255)
            print(json.dumps(samples))
            """
        let output = try command("/usr/bin/python3", ["-c", script, capture?.path ?? ""] + region.map(String.init))
        let samples = try JSONDecoder().decode([Double].self, from: output)
        try assert(!samples.isEmpty, "No pixels sampled in \(region).")
        return samples
    }

    func largestLuminanceChange(_ first: [Double], _ second: [Double]) -> Double {
        zip(first, second).map { abs($0 - $1) }.max() ?? 0
    }

    /// How purple a strip near the column's top reads, as the macOS `columnPurpleness`.
    fileprivate func columnPurpleness(_ id: String, visibleIn container: AccessibleElement) throws -> Double {
        let column = try waitFor(id, timeout: .seconds(10))
        let strip = [column.left + column.width / 5, column.top + 4, column.width * 3 / 5, 6]
        try assert(strip[0] >= container.left && strip[0] + strip[2] <= container.right && strip[1] >= container.top && strip[1] + strip[3] <= container.bottom,
                   "\(id)'s sampled strip \(strip) should be visible in \(container.bounds).")
        let script = """
            import sys
            from PIL import ImageGrab
            x, y, w = map(int, sys.argv[1:4])
            image = ImageGrab.grab().convert('RGB')
            total = samples = 0
            for dy in range(4, 10):
                for step in range(13):
                    r, g, b = image.getpixel((x + int(w * (0.2 + 0.05 * step)), y + dy))
                    total += ((b + r) / 2 - g) / 255
                    samples += 1
            print(total / samples)
            """
        let output = String(decoding: try command("/usr/bin/python3", ["-c", script, String(column.left), String(column.top), String(column.width)]), as: UTF8.self)
        return try unwrap(Double(output.trimmingCharacters(in: .whitespacesAndNewlines)), "the purpleness")
    }

    /// The height Pango gives `text` wrapped at `width` pixels with `tracking`, without extra line
    /// spacing, as the macOS case's `boundingRect` of the kerned title.
    fileprivate func renderedTextHeight(_ text: String, size: Double, weight: String, tracking: Double, width: Int) throws -> Double {
        try appTextLayout(text, size: size, weight: weight, tracking: tracking, width: width).height
    }

    /// The strip of the scroll view's vertical scrollbar, inside the scroll view.
    func verticalScrollerStrip(of id: String) throws -> [Int] {
        let view = try waitFor(id)
        let bars = try queryInside(id, role: "scroll bar").filter { $0.height > $0.width && $0.width > 0 }
        let bar = try unwrap(bars.first, "\(id) should expose a vertical scroller: \(bars.map(\.bounds))")
        let left = max(bar.left, view.left), top = max(bar.top, view.top)
        let right = min(bar.right, view.right), bottom = min(bar.bottom, view.bottom)
        try assert(right > left && bottom > top, "The scroller \(bar.bounds) should lie inside its scroll view \(view.bounds).")
        return [left, top, right - left, bottom - top]
    }

    /// The macOS `assertScrollerRevealsOnlyOnHover`; returns the scroller's strip.
    func assertScrollerRevealsOnlyOnHover(_ id: String, elsewhere: AccessibleElement, named name: String) throws -> [Int] {
        let strip = try verticalScrollerStrip(of: id)
        // Hovering a card re-renders the board, which holds the main thread (and the next frame)
        // for seconds on Linux, so each capture first waits for the app to settle.
        try hover(elsewhere)
        waitForAppToSettle()
        Thread.sleep(forTimeInterval: 2)
        let away = try screenLuminance(strip)
        try attach("the-\(name)-scroller-is-hidden-while-the-pointer-is-elsewhere")
        try attach("the-\(name)-scroller-is-hidden-while-the-pointer-is-elsewhere-close-up", elementID: id)
        try hover(try waitFor(id))
        waitForAppToSettle()
        Thread.sleep(forTimeInterval: 2)
        let hovered = try screenLuminance(strip)
        try attach("the-\(name)-scroller-shows-at-a-subdued-opacity-while-its-content-is-hovered")
        try attach("the-\(name)-scroller-shows-at-a-subdued-opacity-while-its-content-is-hovered-close-up", elementID: id)
        try hover(elsewhere)
        waitForAppToSettle()
        Thread.sleep(forTimeInterval: 2)
        let awayAgain = try screenLuminance(strip)
        try attach("the-\(name)-scroller-hides-again-once-the-pointer-leaves")
        try attach("the-\(name)-scroller-hides-again-once-the-pointer-leaves-close-up", elementID: id)
        let revealChange = largestLuminanceChange(away, hovered)
        try assert(revealChange > 0.06, "Hovering the \(name) should draw its scroller and keep it drawn while the pointer rests there (change \(revealChange)).")
        try assert(revealChange < 0.4, "A hovered \(name) scroller that is not being dragged should be subdued, not fully opaque (change \(revealChange)).")
        let hideChange = largestLuminanceChange(away, awayAgain)
        try assert(hideChange < 0.03, "Moving the pointer off the \(name) should hide its scroller again (change \(hideChange)).")
        return strip
    }

    /// The center of the scroller's knob (GTK exposes no accessible slider): the middle of the
    /// longest run of strip rows that differ from the strip's background while the scroller shows.
    fileprivate func scrollerKnob(strip: [Int]) throws -> (Int, Int) {
        let script = """
            import sys
            from PIL import ImageGrab
            x, y, w, h = map(int, sys.argv[1:5])
            image = ImageGrab.grab().convert('L')
            # Every column of the strip: GTK widens the scrollbar while the pointer is near it,
            # which moves the knob off the strip's middle.
            found = (x + w // 2, 0, 0)
            for column in range(x, x + w):
                values = [image.getpixel((column, yy)) for yy in range(y, y + h)]
                background = max(set(values), key=values.count)
                best = (0, 0); start = None
                for index, value in enumerate(values + [background]):
                    if abs(value - background) > 12:
                        start = index if start is None else start
                    elif start is not None:
                        if index - start > best[1] - best[0]: best = (start, index)
                        start = None
                if best[1] - best[0] > found[2]: found = (column, best[0], best[1] - best[0])
            print(found[0], y + found[1] + found[2] // 2, found[2])
            """
        let output = String(decoding: try command("/usr/bin/python3", ["-c", script] + strip.map(String.init)), as: UTF8.self)
        let values = output.split(separator: " ").compactMap { Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
        try assert(values.count == 3 && values[2] >= 8, "The board scroller should draw its knob: \(output)")
        try assert(Double(values[2]) < 0.9 * Double(strip[3]), "The knob should be shorter than its scroller's strip, not the whole strip: \(output)")
        return (values[0], values[1])
    }
}
