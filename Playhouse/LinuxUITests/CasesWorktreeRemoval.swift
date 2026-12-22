import Foundation

/// Task worktrees removed in the background, worktrees Git lost track of, and pull requests
/// whose worktree folder is gone: the GTK ports of the macOS cases of the same names.
extension LinuxUIFixture {
    /// A repository whose `node_modules` is ignored, as a JavaScript project's is.
    private func makeIgnoredDependenciesRepositoryRemoval(_ name: String) throws -> URL {
        let repository = dataDirectory.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: repository, withIntermediateDirectories: true)
        try runGit(repository, "init", "--initial-branch=main")
        try runGit(repository, "config", "user.name", "Playhouse Test")
        try runGit(repository, "config", "user.email", "playhouse-test@example.invalid")
        try "node_modules/\n".write(to: repository.appendingPathComponent(".gitignore"), atomically: true, encoding: .utf8)
        try "background removal fixture\n".write(to: repository.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
        try runGit(repository, "add", ".gitignore", "README.md")
        try runGit(repository, "commit", "-m", "Baseline")
        return repository
    }

    /// A large ignored folder like the `node_modules` an agent installs.
    private func fillDependenciesRemoval(_ worktree: URL, count: Int) throws {
        for index in 0..<count {
            let package = worktree.appendingPathComponent("node_modules/package-\(index / 100)", isDirectory: true)
            try FileManager.default.createDirectory(at: package, withIntermediateDirectories: true)
            try "module.exports = 1;\n".write(to: package.appendingPathComponent("file-\(index).js"), atomically: false, encoding: .utf8)
        }
    }

    private var pendingDeletionDirectoryRemoval: URL {
        dataDirectory.appendingPathComponent("task-worktrees/.pending-deletion", isDirectory: true)
    }

    private func pendingDeletionsRemoval() -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: pendingDeletionDirectoryRemoval, includingPropertiesForKeys: nil)) ?? [])
            .sorted { $0.path < $1.path }
    }

    private func listedWorktreesRemoval(_ repository: URL) throws -> [String] {
        try runGitOutput(repository, "worktree", "list", "--porcelain").split(whereSeparator: \.isNewline)
            .filter { $0.hasPrefix("worktree ") }.map { String($0.dropFirst("worktree ".count)) }
    }

    /// A branch Git still thinks is checked out can't be checked out again.
    private func assertBranchFreeRemoval(_ repository: URL, _ branch: String) throws {
        let checkout = dataDirectory.appendingPathComponent("branch-check-\(UUID().uuidString.prefix(8))")
        try runGit(repository, "worktree", "add", checkout.path, branch)
        try runGit(repository, "worktree", "remove", checkout.path)
    }

    /// Deletes the worktree's admin entry under its repository's `.git/worktrees`, as a removal
    /// Git half finished leaves it, so Git can no longer read the worktree.
    private func orphanWorktreeRemoval(_ worktree: URL) throws {
        let admin = try runGitOutput(worktree, "rev-parse", "--git-dir")
        try FileManager.default.removeItem(atPath: admin)
        try assert((try? runGitOutput(worktree, "status")) == nil, "Git can no longer read the orphaned worktree.")
    }

    /// Opens the card's context menu and chooses Delete Task, as the macOS helper.
    private func deleteTaskFromContextMenuRemoval(_ title: String) throws {
        let id = try taskID(named: title)
        try rightClick(waitFor("task-card-\(id)", timeout: .seconds(5)))
        try click(waitFor("delete-task-menu-item", timeout: .seconds(5)))
    }

    private func worktreeRemoval(_ title: String) throws -> [String: Any] {
        try unwrap((taskRecord(named: title)?["repositoryWorktrees"] as? [[String: Any]])?.first, "the worktree of \(title)")
    }

    // case-contract: test_task_done_and_delete_remove_worktrees_in_background | Moving a reviewed task whose worktree holds a large ignored node_modules folder to Done answers without waiting for its files: before the move returns, the worktree folder is renamed aside into the worktree root's pending-deletion folder and pruned from Git, so its path is gone, `git worktree list` no longer lists it and its branch can be checked out again, while reading the task, its conversation history and its pull request status answer at once. Its files are deleted in the background, which is recorded with its duration, and the renamed folder is gone once that finishes. Deleting a task removes its worktree the same way. A background deletion that fails is recorded with its error and duration and neither fails nor undoes the move; its renamed folder stays in the pending-deletion folder, and a later daemon deletes it in the background, recording a recovery sweep. In the window the task shows in Done as soon as it is dropped there.
    func test_task_done_and_delete_remove_worktrees_in_background() throws {
        codexFixtureExecutable = try makeCodexFixture(emptyQuestions: false).path
        // A folder a daemon that quit before deleting it left behind; the app's daemon deletes it.
        let leftover = pendingDeletionDirectoryRemoval.appendingPathComponent("leftover-\(UUID().uuidString)", isDirectory: true)
        try fillDependenciesRemoval(leftover, count: 50)
        let repository = try makeIgnoredDependenciesRepositoryRemoval("background-removal-ui")
        try launchApp(defaultParent: fixture.parent.path, environmentOverrides: ["PLAYHOUSE_E2E_WORKTREE_DELETE_DELAY_SECONDS": "15"])
        try waitUntil(timeout: .seconds(40), "The daemon's sweep deletes the leftover folder.") { !FileManager.default.fileExists(atPath: leftover.path) }
        try waitUntil(timeout: .seconds(10), "The recovery sweep's deletion is recorded.") {
            try diagnosticEvents().contains { $0["event"] as? String == "worktree.removal.delete_succeeded" && $0["reason"] as? String == "recovery" }
        }

        _ = try runCLI(["task", "create", "--title", "Background Done UI", "--prompt", "Fixture task description.", "--repo", repository.path])
        try openTask(named: "Background Done UI")
        try completeCurrentTaskWithFixtureAnswers(taskTitle: "Background Done UI")
        try click(waitFor("back-to-board-button"))
        let record = try worktreeRemoval("Background Done UI")
        let worktree = URL(fileURLWithPath: try unwrap(record["worktreePath"] as? String, "the worktree path"))
        let branch = try unwrap(record["branch"] as? String, "the branch")
        try fillDependenciesRemoval(worktree, count: 1000)
        try dragTaskToDone(taskCard(named: "Background Done UI", timeout: .seconds(5)))
        let dropped = Date()
        try waitUntil(timeout: .seconds(5), "The task is Done as soon as it is dropped there.") {
            try taskRecord(named: "Background Done UI")?["status"] as? String == "Done"
        }
        try assert(Date().timeIntervalSince(dropped) < 6, "Done must not wait for the worktree's files to be deleted.")
        try assert(try query("alert") == nil, "No error alert appears.")
        try assert(!FileManager.default.fileExists(atPath: worktree.path), "The worktree folder is renamed aside before the move answers.")
        let pending = pendingDeletionsRemoval()
        try assert(pending.count == 1, "The renamed worktree waits in the pending-deletion folder: \(pending)")
        try assert(FileManager.default.fileExists(atPath: pending[0].appendingPathComponent("node_modules").path), "Its files are still being deleted.")
        try assert(!(try listedWorktreesRemoval(repository)).contains(worktree.path), "Git no longer lists the removed worktree.")
        try assertBranchFreeRemoval(repository, branch)
        try runGit(repository, "show-ref", "--verify", "--quiet", "refs/heads/\(branch)")
        let doneTaskID = try taskID(named: "Background Done UI")
        let readStarted = Date()
        _ = try runCLI(["conversation", "history", doneTaskID])
        _ = try runCLI(["task", "pr", "status", doneTaskID], extraEnvironment: try makeGitHubStateFixture(expectedNumbers: []))
        try assert(Date().timeIntervalSince(readStarted) < 6, "Reading the history and pull requests doesn't wait for the deletion.")
        try assert(FileManager.default.fileExists(atPath: pending[0].path), "The deletion is still held back while the task is read.")
        try attach("Done answers while the worktree's files are still being deleted")
        try assertTaskArchived("Background Done UI")
        try waitUntil(timeout: .seconds(40), "The background deletion removes the renamed worktree.") { !FileManager.default.fileExists(atPath: pending[0].path) }
        // The deletion is recorded just after the folder goes.
        try waitUntil(timeout: .seconds(10), "The deletion is recorded with its duration.") {
            try diagnosticEvents().contains {
                $0["event"] as? String == "worktree.removal.delete_succeeded" && $0["pendingDeletionPath"] as? String == pending[0].path
                    && $0["durationMilliseconds"] != nil
            }
        }

        // Deleting a task removes its worktree the same way.
        _ = try runCLI(["task", "create", "--title", "Background delete UI", "--prompt", "Fixture task description.", "--repo", repository.path])
        try openTask(named: "Background delete UI")
        try completeCurrentTaskWithFixtureAnswers(taskTitle: "Background delete UI")
        try click(waitFor("back-to-board-button"))
        let deletedWorktree = URL(fileURLWithPath: try unwrap(try worktreeRemoval("Background delete UI")["worktreePath"] as? String, "the worktree path"))
        try fillDependenciesRemoval(deletedWorktree, count: 300)
        let deletedTaskID = try taskID(named: "Background delete UI")
        try deleteTaskFromContextMenuRemoval("Background delete UI")
        try click(waitFor("confirm-delete-task-button", timeout: .seconds(5)))
        try waitUntil(timeout: .seconds(6), "The delete doesn't wait for the worktree's files.") { (try? taskRecord(named: "Background delete UI")) == nil }
        try assert(!FileManager.default.fileExists(atPath: deletedWorktree.path), "The deleted task's worktree folder is renamed aside.")
        try assert(!(try listedWorktreesRemoval(repository)).contains(deletedWorktree.path), "Git no longer lists the deleted task's worktree.")
        let pendingDelete = pendingDeletionsRemoval()
        try assert(pendingDelete.count == 1, "The deleted task's worktree waits in the pending-deletion folder.")
        // A folder that can't leave the pending-deletion folder can't be deleted: the failure is
        // recorded, the delete stands and the folder waits for a later sweep.
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: pendingDeletionDirectoryRemoval.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: pendingDeletionDirectoryRemoval.path) }
        try waitUntil(timeout: .seconds(40), "The failed deletion is recorded with its error and duration.") {
            try diagnosticEvents().contains {
                $0["event"] as? String == "worktree.removal.delete_failed" && $0["pendingDeletionPath"] as? String == pendingDelete[0].path
                    && $0["errorDescription"] != nil && $0["durationMilliseconds"] != nil
            }
        }
        try assert(FileManager.default.fileExists(atPath: pendingDelete[0].path), "A failed deletion leaves the renamed folder for the sweep.")
        try assert(try query("task-card-\(deletedTaskID)") == nil, "A failed background deletion doesn't bring the task back.")
        try assert(try query("alert") == nil, "No error alert appears.")
    }

    // case-contract: test_task_done_removes_orphaned_worktree | A task whose worktree Git no longer knows (its admin entry under the repository's .git/worktrees is gone, as a removal Git half finished leaves it, so every Git command in the folder fails) still moves to Done without confirmation: the move records the worktree as orphaned instead of failing on git status, renames it aside and deletes it in the background, so its folder is gone afterwards and Git doesn't list it. Deleting a task whose worktree is orphaned the same way succeeds and removes the folder. In the window, dropping the orphaned task on Done moves it to Done with no error alert.
    func test_task_done_removes_orphaned_worktree() throws {
        codexFixtureExecutable = try makeCodexFixture(emptyQuestions: false).path
        try launchApp(defaultParent: fixture.parent.path)
        _ = try runCLI(["task", "create", "--title", "Orphaned Done UI", "--prompt", "Fixture task description.", "--repo", fixture.primary.path])
        try openTask(named: "Orphaned Done UI")
        try completeCurrentTaskWithFixtureAnswers(taskTitle: "Orphaned Done UI")
        try click(waitFor("back-to-board-button"))
        let worktree = URL(fileURLWithPath: try unwrap(try worktreeRemoval("Orphaned Done UI")["worktreePath"] as? String, "the worktree path"))
        try orphanWorktreeRemoval(worktree)
        try dragTaskToDone(taskCard(named: "Orphaned Done UI", timeout: .seconds(5)))
        try assert(staysFalse(for: 2) { try query("name:Discard Changes and Mark Done") != nil }, "An orphaned worktree has no changes to confirm discarding.")
        try waitUntil(timeout: .seconds(15), "The orphaned task moves to Done.") {
            try taskRecord(named: "Orphaned Done UI")?["status"] as? String == "Done"
        }
        try assert(try query("alert") == nil, "No error alert appears.")
        try assert(!FileManager.default.fileExists(atPath: worktree.path), "The orphaned worktree's folder is taken away.")
        try assert(!(try listedWorktreesRemoval(fixture.primary)).contains(worktree.path), "Git doesn't list the orphaned worktree.")
        try assert(try diagnosticEvents().contains { $0["event"] as? String == "worktree.check_changes.orphaned" && $0["worktreePath"] as? String == worktree.path },
                   "The change check records the orphaned worktree instead of failing.")
        try attach("An orphaned worktree's task moves to Done without an error")
        try assertTaskArchived("Orphaned Done UI")
        try waitUntil(timeout: .seconds(40), "The orphaned folder is deleted in the background.") { pendingDeletionsRemoval().isEmpty }

        _ = try runCLI(["task", "create", "--title", "Orphaned delete UI", "--prompt", "Fixture task description.", "--repo", fixture.primary.path])
        try openTask(named: "Orphaned delete UI")
        try completeCurrentTaskWithFixtureAnswers(taskTitle: "Orphaned delete UI")
        try click(waitFor("back-to-board-button"))
        let deletedWorktree = URL(fileURLWithPath: try unwrap(try worktreeRemoval("Orphaned delete UI")["worktreePath"] as? String, "the worktree path"))
        try orphanWorktreeRemoval(deletedWorktree)
        try deleteTaskFromContextMenuRemoval("Orphaned delete UI")
        // A task with a conversation still asks before it is deleted.
        try click(waitFor("confirm-delete-task-button", timeout: .seconds(5)))
        try waitUntil(timeout: .seconds(10), "The orphaned task is deleted.") { (try? taskRecord(named: "Orphaned delete UI")) == nil }
        try assert(try query("alert") == nil, "No error alert appears.")
        try assert(!FileManager.default.fileExists(atPath: deletedWorktree.path), "The orphaned worktree's folder is taken away.")
        try waitUntil(timeout: .seconds(40), "The orphaned folder of the deleted task is deleted.") { pendingDeletionsRemoval().isEmpty }
    }

    // case-contract: test_task_pr_status_survives_missing_worktree | A task in Review whose linked pull request's worktree folder vanishes while a probe reads from it, whose worktree Git later lost track of, and whose worktree folder was then deleted by hand, still reads its pull request: a probe that loses its folder midway is retried once from the repository, `task pr status` runs GitHub CLI from the repository instead of the broken or missing folder and returns the pull request with the worktree's path, and once the pull request merged the task moves to Done. In the window the card keeps its pull request link and no pull request alert appears when the folder vanishes during a probe or is missing; when every probe fails the same way, the alert shows once and a later probe that fails the same way doesn't show it again.
    func test_task_pr_status_survives_missing_worktree() throws {
        codexFixtureExecutable = try makeCodexFixture(emptyQuestions: false).path
        let ghEnvironment = try makeGitHubStateFixture(expectedNumbers: [])
        let stateURL = URL(fileURLWithPath: try unwrap(ghEnvironment["PLAYHOUSE_E2E_GH_STATE_PATH"], "gh state"))
        let callsURL = URL(fileURLWithPath: try unwrap(ghEnvironment["PLAYHOUSE_E2E_GH_CALL_LOG"], "gh call log"))
        func callCount() -> Int { ((try? String(contentsOf: callsURL, encoding: .utf8)) ?? "").split(whereSeparator: \.isNewline).count }
        try launchApp(defaultParent: fixture.parent.path, environmentOverrides: ghEnvironment.merging(Self.prCheckCooldownEnvironment) { $1 })
        let created = try unwrap(try runCLI(["task", "create", "--title", "Missing worktree PR UI", "--prompt", "Fixture task description.", "--repo", fixture.primary.path])["result"] as? [String: Any], "created task")
        let taskID = try unwrap(created["id"] as? String, "task ID")
        try setPullRequestMode("manual", taskID: taskID)
        try openTask(named: "Missing worktree PR UI")
        try completeCurrentTaskWithFixtureAnswers(taskTitle: "Missing worktree PR UI")
        try click(waitFor("back-to-board-button"))
        let record = try worktreeRemoval("Missing worktree PR UI")
        let worktree = URL(fileURLWithPath: try unwrap(record["worktreePath"] as? String, "the worktree path"))
        let branch = try unwrap(record["branch"] as? String, "the branch")
        let url = "https://github.com/playhouse-test/fixture/pull/641"
        try "head.\(branch)=641\n".write(to: stateURL, atomically: true, encoding: .utf8)
        _ = try runCLI(["task", "pr", "link", taskID, "--worktree", worktree.path, "--url", url], extraEnvironment: ghEnvironment)
        let linkID = "task-pr-link-\(taskID)-641"
        _ = try waitFor(linkID, timeout: .seconds(20))
        func probeAgain(_ message: String) throws {
            let before = callCount()
            Thread.sleep(forTimeInterval: Self.prCheckCooldown + 0.2)
            try activateOtherAppThenReturn()
            try waitUntil(timeout: .seconds(20), message) { callCount() > before }
        }

        // The folder vanishes while a probe reads from it.
        try "head.\(branch)=641\n641.hide-folder=\(worktree.path)\n".write(to: stateURL, atomically: true, encoding: .utf8)
        try probeAgain("Regaining focus probes the pull request while its folder vanishes.")
        try waitUntil(timeout: .seconds(10), "The folder vanished during the probe.") { !FileManager.default.fileExists(atPath: worktree.path) }
        try assert(staysFalse(for: 3) { try query("alert") != nil }, "A worktree folder that vanishes during the probe doesn't fail it.")
        try assert(try query(linkID) != nil, "The card keeps its pull request link.")
        try FileManager.default.moveItem(at: URL(fileURLWithPath: worktree.path + ".hidden"), to: worktree)
        try "head.\(branch)=641\n".write(to: stateURL, atomically: true, encoding: .utf8)

        // Git loses track of the worktree, then its folder is deleted by hand.
        try orphanWorktreeRemoval(worktree)
        try FileManager.default.removeItem(at: worktree)
        try probeAgain("Regaining focus probes the pull request of the missing worktree.")
        try assert(staysFalse(for: 3) { try query("alert") != nil }, "A missing worktree folder doesn't fail the pull request probe.")
        try waitUntil(timeout: .seconds(10), "The probe still reads the pull request's checks.") { try query(linkID)?.value == "green" }
        _ = try revealOnBoard(linkID)
        try attach("The card keeps its pull request after the worktree folder was deleted")
        try attach("The card's pull request link with its worktree folder gone", elementID: "task-card-\(taskID)")
        let status = try unwrap(try runCLI(["task", "pr", "status", taskID], extraEnvironment: ghEnvironment)["result"] as? [[String: Any]], "pull request status")
        try assert(status.map { $0["number"] as? Int ?? 0 } == [641], "Status lists the pull request: \(status)")
        try assert(status.first?["worktreePath"] as? String == worktree.path, "Status keeps the worktree's path.")

        // A probe that keeps failing the same way alerts once.
        try "head.\(branch)=641\n641.checks=unknown-state\n".write(to: stateURL, atomically: true, encoding: .utf8)
        try probeAgain("Regaining focus probes again.")
        _ = try waitForAlert(title: "Pull request operation failed", timeout: .seconds(10))
        try attach("A failing probe raises the alert once")
        try dismissAlert("OK")
        try probeAgain("Regaining focus probes once more.")
        try assert(staysFalse(for: 3) { try query("alert") != nil }, "The same failure on a later probe doesn't raise the alert again.")

        try "head.\(branch)=641\n641=merged\n".write(to: stateURL, atomically: true, encoding: .utf8)
        try probeAgain("Regaining focus reads the merged pull request.")
        try dragTaskToDone(waitFor("task-card-\(taskID)"))
        try waitUntil(timeout: .seconds(15), "The merge is confirmed without the worktree folder and the task moves to Done.") {
            try taskRecord(id: taskID)?["status"] as? String == "Done"
        }
        try assert(try query("alert") == nil, "No error alert appears.")
    }

    static let casesWorktreeRemoval: [String: LinuxUICase] = [
        "test_task_done_and_delete_remove_worktrees_in_background": { try $0.test_task_done_and_delete_remove_worktrees_in_background() },
        "test_task_done_removes_orphaned_worktree": { try $0.test_task_done_removes_orphaned_worktree() },
        "test_task_pr_status_survives_missing_worktree": { try $0.test_task_pr_status_survives_missing_worktree() },
    ]
}
