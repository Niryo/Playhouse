import AppKit
import CoreGraphics
import CryptoKit
import Darwin
import Foundation
import Network
import XCTest
import SQLite3
import Vision

extension PlayhouseUITests {
    // case-contract: test_task_repository_default_branch_from_uses_fresh_origin | With no branch-from given, adding a repository runs no Git: the pending record leaves its branch-from and merge target undecided until its chip's settings open (`task repository resolve`) or the task starts. Opening them saves and shows the defaults, and resolving again leaves them as saved, while resolving a repository the task lacks fails as not found. A repository without an origin remote keeps its local default branch, while a repository whose origin has the default branch resolves to origin's remote-tracking branch as the pending branch-from. Starting the task fetches origin first, so the worktree starts from origin's latest commit even when the local default branch and its remote-tracking ref are stale and the local branch holds unpushed commits, without making the remote branch the task branch's upstream. When origin can't be reached at start, the task still starts from the last fetched origin commit.
    func test_task_repository_default_branch_from_uses_fresh_origin() throws {
        codexFixtureExecutable = try makeCodexFixture(emptyQuestions: false).path
        launchApp(defaultParent: fixture.parent.path)
        let badge = element("conversation-repository-badge-primary")
        let branchFromValue = element("conversation-repository-branch-from-value")
        func showBranchFrom(taskTitle: String, expected: String, screenshot: String) {
            openTask(named: taskTitle)
            XCTAssertTrue(badge.waitToExist(timeout: 5))
            badge.click()
            XCTAssertTrue(branchFromValue.waitToExist(timeout: 5), app.debugDescription)
            // Opening the chip's settings is what works the default out with Git.
            XCTAssertTrue(
                waitUntil({ accessibleLabelOrValue(of: branchFromValue) == expected }, timeout: 10),
                "The chip's settings should show the resolved default \(expected): \(app.debugDescription)"
            )
            attachScreenshot(named: screenshot)
            app.typeKey(.escape, modifierFlags: [])
            XCTAssertTrue(waitForDisappearance(branchFromValue), "Dismissing the editor should close it before the turn starts.")
        }

        let localTitle = "Default branch-from without origin"
        let localTask = try runCLI([
            "task", "create", "--title", localTitle, "--prompt", "Fixture task description.", "--repo", fixture.primary.path,
        ])["result"] as? [String: Any]
        let localTaskID = try XCTUnwrap(localTask?["id"] as? String)
        // Adding the repository runs no Git: its defaults wait until the chip opens or the task starts.
        let undecided = try XCTUnwrap(repositoryRecord(taskID: localTaskID, repositoryPath: fixture.primary.path))
        XCTAssertEqual(undecided["branchFrom"] as? String, "")
        XCTAssertNil(undecided["mergeTarget"] as? String)
        showBranchFrom(taskTitle: localTitle, expected: "main", screenshot: "Without an origin the default branch-from stays local")
        XCTAssertTrue(waitForRepositoryValue(taskID: localTaskID, repositoryPath: fixture.primary.path, key: "branchFrom", expected: "main"))
        XCTAssertTrue(waitForRepositoryValue(taskID: localTaskID, repositoryPath: fixture.primary.path, key: "mergeTarget", expected: "main"))
        // Reopening shows the saved defaults; a repository the task lacks has none to resolve.
        showBranchFrom(taskTitle: localTitle, expected: "main", screenshot: "Reopened settings keep the resolved branch-from")
        let missing = try runCLI(["task", "repository", "resolve", localTaskID, "--repo", fixture.custom.path], expectedStatus: 3)
        XCTAssertEqual((missing["error"] as? [String: Any])?["code"] as? String, "not_found")

        let remote = runDirectory.appendingPathComponent("default-branch-from-origin.git", isDirectory: true)
        XCTAssertFalse(FileManager.default.fileExists(atPath: remote.path), "Each UI case should use a fresh owned bare remote.")
        try FileManager.default.createDirectory(at: remote, withIntermediateDirectories: true)
        try runGit(remote, "init", "--bare")
        try runGit(fixture.primary, "remote", "add", "origin", remote.path)
        addTeardownBlock { [self] in try? runGit(fixture.primary, "remote", "remove", "origin") }
        try runGit(fixture.primary, "push", "--quiet", "origin", "main")
        let staleTracking = try runGitOutput(fixture.primary, "rev-parse", "refs/remotes/origin/main").trimmingCharacters(in: .whitespacesAndNewlines)

        let title = "Default branch-from from origin"
        let created = try runCLI([
            "task", "create", "--title", title, "--prompt", "Fixture task description.", "--repo", fixture.primary.path,
        ])["result"] as? [String: Any]
        let taskID = try XCTUnwrap(created?["id"] as? String)
        // Publishing on Review would set the branch's upstream itself and hide a tracked base.
        try setPullRequestMode("manual", taskID: taskID)
        let pending = try XCTUnwrap(repositoryRecord(taskID: taskID, repositoryPath: fixture.primary.path))
        XCTAssertEqual(pending["isPending"] as? Bool, true)
        XCTAssertEqual(pending["branchFrom"] as? String, "")
        showBranchFrom(taskTitle: title, expected: "origin/main", screenshot: "With an origin the default branch-from is origin's branch")
        XCTAssertTrue(waitForRepositoryValue(taskID: taskID, repositoryPath: fixture.primary.path, key: "branchFrom", expected: "origin/main"))

        // Origin moves ahead without this repository fetching, and local main gains an unpushed commit.
        let clone = runDirectory.appendingPathComponent("default-branch-from-clone", isDirectory: true)
        _ = try runGitOutput(runDirectory, "clone", "--quiet", "--branch", "main", remote.path, clone.path)
        try "Landed on origin after the task was created.\n".write(to: clone.appendingPathComponent("origin-only.txt"), atomically: true, encoding: .utf8)
        try runGit(clone, "add", "origin-only.txt")
        try runGit(clone, "commit", "-m", "Origin-only commit")
        try runGit(clone, "push", "--quiet", "origin", "main")
        let originHead = try runGitOutput(clone, "rev-parse", "HEAD").trimmingCharacters(in: .whitespacesAndNewlines)
        try "Unpushed local commit.\n".write(to: fixture.primary.appendingPathComponent("local-only.txt"), atomically: true, encoding: .utf8)
        try runGit(fixture.primary, "add", "local-only.txt")
        try runGit(fixture.primary, "commit", "-m", "Local-only commit")
        let localHead = try runGitOutput(fixture.primary, "rev-parse", "main").trimmingCharacters(in: .whitespacesAndNewlines)
        XCTAssertEqual(
            try runGitOutput(fixture.primary, "rev-parse", "refs/remotes/origin/main").trimmingCharacters(in: .whitespacesAndNewlines),
            staleTracking
        )

        try completeCurrentTaskWithFixtureAnswers(taskTitle: title)
        let started = try XCTUnwrap(repositoryRecord(taskID: taskID, repositoryPath: fixture.primary.path))
        XCTAssertEqual(started["isPending"] as? Bool, false)
        XCTAssertEqual(started["branchFrom"] as? String, "origin/main")
        let worktree = URL(fileURLWithPath: try XCTUnwrap(started["worktreePath"] as? String), isDirectory: true)
        let taskBranch = try XCTUnwrap(started["branch"] as? String)
        XCTAssertEqual(try runGitOutput(worktree, "rev-parse", "HEAD").trimmingCharacters(in: .whitespacesAndNewlines), originHead)
        XCTAssertTrue(FileManager.default.fileExists(atPath: worktree.appendingPathComponent("origin-only.txt").path))
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: worktree.appendingPathComponent("local-only.txt").path),
            "The local-only commit must not be the task's base."
        )
        XCTAssertEqual(
            try runGitOutput(fixture.primary, "rev-parse", "refs/remotes/origin/main").trimmingCharacters(in: .whitespacesAndNewlines),
            originHead
        )
        XCTAssertEqual(
            try runGitOutput(fixture.primary, "rev-parse", "main").trimmingCharacters(in: .whitespacesAndNewlines),
            localHead,
            "Starting must not move local main."
        )
        let upstream = try runGitOutput(worktree, "config", "--default", "", "--get", "branch.\(taskBranch).remote")
        XCTAssertEqual(upstream.trimmingCharacters(in: .whitespacesAndNewlines), "", "The origin base must not become the task branch's upstream.")
        attachScreenshot(named: "Task started from origin's latest commit")

        let offlineTitle = "Default branch-from while offline"
        let offline = try runCLI([
            "task", "create", "--title", offlineTitle, "--prompt", "Fixture task description.", "--repo", fixture.primary.path,
        ])["result"] as? [String: Any]
        let offlineID = try XCTUnwrap(offline?["id"] as? String)
        try setPullRequestMode("manual", taskID: offlineID)
        // Never opened, so the first send works the default out as the task starts.
        XCTAssertEqual(try repositoryRecord(taskID: offlineID, repositoryPath: fixture.primary.path)?["branchFrom"] as? String, "")
        try runGit(fixture.primary, "remote", "set-url", "origin", runDirectory.appendingPathComponent("unreachable-origin.git").path)
        openTask(named: offlineTitle)
        try completeCurrentTaskWithFixtureAnswers(taskTitle: offlineTitle)
        let offlineStarted = try XCTUnwrap(repositoryRecord(taskID: offlineID, repositoryPath: fixture.primary.path))
        XCTAssertEqual(offlineStarted["isPending"] as? Bool, false)
        XCTAssertEqual(offlineStarted["branchFrom"] as? String, "origin/main")
        let offlineWorktree = URL(fileURLWithPath: try XCTUnwrap(offlineStarted["worktreePath"] as? String), isDirectory: true)
        XCTAssertEqual(try runGitOutput(offlineWorktree, "rev-parse", "HEAD").trimmingCharacters(in: .whitespacesAndNewlines), originHead)
        attachScreenshot(named: "Offline start uses the last fetched origin commit")
    }
    // case-contract: test_task_repository_edit_rejects_stale_validation_after_removal | If a pending repository is removed while its settings are being validated, the stale edit is rejected and the newer repository removal and context root remain saved.
    func test_task_repository_edit_rejects_stale_validation_after_removal() throws {
        // The window validates the edit with real Git; the staged wrapper parks that call
        // for this repository so the CLI removal can land first.
        launchApp(defaultParent: fixture.parent.path, environmentOverrides: try makeGitHoldEnvironment())
        let title = "Concurrent repository edit"
        let created = try runCLI([
            "task", "create", "--title", title, "--prompt", "Fixture task description.",
            "--repo", fixture.primary.path,
            "--root", fixture.custom.path,
        ])["result"] as? [String: Any]
        let taskID = try XCTUnwrap(created?["id"] as? String)
        openTask(named: title)
        let badge = element("conversation-repository-badge-primary")
        XCTAssertTrue(badge.waitToExist(timeout: 5))
        badge.click()
        // Opening the settings works the defaults out with Git; let that finish so the
        // barrier below holds the save's own Git call.
        XCTAssertTrue(waitForRepositoryValue(taskID: taskID, repositoryPath: fixture.primary.path, key: "branchFrom", expected: "main"))
        element("conversation-repository-branch-edit").click()
        replaceText(element("conversation-repository-branch"), with: "stale-ui-edit")

        let barrier = try GitHoldBarrier(repositoryURL: fixture.primary)
        element("conversation-repository-branch-save").click()
        var barrierReleased = false
        defer {
            if !barrierReleased { try? barrier.release() }
        }
        try barrier.waitForHeldCall()
        let removed = try runCLI(["task", "repository", "remove", taskID, "--repo", fixture.primary.path])
        let removedTask = try XCTUnwrap(removed["result"] as? [String: Any])
        XCTAssertEqual((removedTask["repositoryWorktrees"] as? [Any])?.count, 0)
        XCTAssertEqual(removedTask["workspaceRoots"] as? [String], [fixture.custom.path])
        XCTAssertEqual(removedTask["contextFolders"] as? [String], [fixture.custom.path])

        try barrier.release()
        barrierReleased = true
        let error = element("codex-chat-error")
        XCTAssertTrue(error.waitToExist(timeout: 10), "The stale repository edit should be reported in the conversation.")
        XCTAssertTrue(error.label.localizedCaseInsensitiveContains("settings changed"), error.label)
        let fresh = try XCTUnwrap(taskRecord(id: taskID))
        XCTAssertEqual((fresh["repositoryWorktrees"] as? [Any])?.count, 0)
        XCTAssertEqual(fresh["workspaceRoots"] as? [String], [fixture.custom.path])
        XCTAssertEqual(fresh["contextFolders"] as? [String], [fixture.custom.path])
        attachScreenshot(named: "Concurrent repository removal rejects a stale settings save")
    }
    // case-contract: test_task_repository_removal_preserves_state_on_dirty_worktree | Removing one of two pending repositories leaves the remaining repository in task context and remembered settings, while preserving the removed source repository; the next task restores only the remaining remembered repository. Removing a pending repository preserves other context folders; removing a clean managed worktree through the GUI waits for an active turn, while the task repository API removes it from context immediately and defers clean worktree deletion until the turn releases; a bridge service restart preserves the cleanup intent and a fresh request completes removal, while a deferred cleanup whose worktree was deleted before the restart is cleared once, without a failure, and no later request retries it; if the active turn writes files before release, deferred cleanup preserves that worktree and its changes; a dirty worktree rejects removal and preserves its task record and files.
    func test_task_repository_removal_preserves_state_on_dirty_worktree() throws {
        codexFixtureExecutable = try makeCodexFixture(emptyQuestions: false).path
        // Its own daemon, so killing it below leaves the UI runner's shared one alone.
        let daemonEnvironment = ["PLAYHOUSE_BRIDGE_SERVICE_NAME": "\(serviceName!).repo-removal-\(UUID().uuidString.prefix(8))"]
        launchApp(defaultParent: fixture.parent.path, environmentOverrides: daemonEnvironment)

        let soleTitle = "Two repository removal through UI"
        let sole = try runCLI(["task", "create", "--title", soleTitle, "--prompt", "Fixture task description.", "--repo", fixture.primary.path, "--repo", fixture.secondary.path])["result"] as? [String: Any]
        let soleID = try XCTUnwrap(sole?["id"] as? String)
        openTask(named: soleTitle)
        element("remove-conversation-repository-primary").click()
        XCTAssertTrue(waitUntil({
            guard let result = try? self.taskRecord(id: soleID),
                  let records = result["repositoryWorktrees"] as? [[String: Any]] else { return false }
            return records.count == 1 && records[0]["repositoryPath"] as? String == self.fixture.secondary.path
        }, timeout: 10), "Removing one pending repository should preserve the other attachment.")
        XCTAssertEqual(try taskRecord(id: soleID)?["workspaceRoots"] as? [String], [fixture.secondary.path])
        XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.primary.path))
        assertLastSelectedRepositories([fixture.secondary.path])

        element("back-to-board-button").click()
        element("new-task-button").click()
        let restoredTitle = element("empty-conversation-repository-title")
        XCTAssertTrue(restoredTitle.waitToExist(timeout: 5), "A new task should restore the remaining remembered repository.")
        // The remembered selection loads after the empty conversation first renders.
        XCTAssertTrue(waitUntil({ self.accessibleLabelOrValue(of: restoredTitle) == "secondary" }, timeout: 5),
                      "A new task should restore the remaining remembered repository, not \(accessibleLabelOrValue(of: restoredTitle)).")
        // The title names the saved repositories while they are still being attached, so the
        // header's chip, which shows once one is attached, can follow it a moment later.
        XCTAssertTrue(element("conversation-repository-badge-secondary").waitToExist(timeout: 5), "The new task attaches the remaining remembered repository.")
        XCTAssertFalse(element("conversation-repository-badge-primary").exists)
        attachScreenshot(named: "New task restores only the repository that remains selected")

        element("back-to-board-button").click()
        let pendingTitle = "Pending repository removal through UI"
        let pending = try runCLI([
            "task", "create", "--title", pendingTitle, "--prompt", "Fixture task description.",
            "--repo", fixture.primary.path,
            "--root", fixture.custom.path,
        ])["result"] as? [String: Any]
        let pendingID = try XCTUnwrap(pending?["id"] as? String)
        openTask(named: pendingTitle)
        element("remove-conversation-repository-primary").click()
        XCTAssertTrue(waitUntil({
            guard let result = try? self.taskRecord(id: pendingID),
                  let records = result["repositoryWorktrees"] as? [[String: Any]] else { return false }
            return records.isEmpty
        }, timeout: 10), "Removing a pending repository should update the persisted task.")
        let pendingAfterRemoval = try XCTUnwrap(taskRecord(id: pendingID))
        XCTAssertEqual(pendingAfterRemoval["workspaceRoots"] as? [String], [fixture.custom.path])
        XCTAssertEqual(pendingAfterRemoval["contextFolders"] as? [String], [fixture.custom.path])
        XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.primary.path), "The source repository must remain on disk.")

        element("back-to-board-button").click()
        let cleanTitle = "Clean active repository removal through API"
        let cleanActive = try runCLI([
            "task", "create", "--title", cleanTitle, "--prompt", "Fixture task description.",
            "--repo", fixture.alternate.path,
            "--root", fixture.custom.path,
        ])["result"] as? [String: Any]
        let cleanActiveID = try XCTUnwrap(cleanActive?["id"] as? String)
        openTask(named: cleanTitle)
        try completeCurrentTaskWithFixtureAnswers(taskTitle: cleanTitle)
        let cleanRecord = try XCTUnwrap(repositoryRecord(taskID: cleanActiveID, repositoryPath: fixture.alternate.path))
        let cleanWorktreePath = try XCTUnwrap(cleanRecord["worktreePath"] as? String)
        let cleanReservation = try ConversationTurnLockBarrier(dataDirectory: dataDirectory, taskID: cleanActiveID)
        var cleanReservationReleased = false
        defer {
            if !cleanReservationReleased { try? cleanReservation.release() }
        }
        _ = try runCLI(["task", "repository", "remove", cleanActiveID, "--repo", fixture.alternate.path], extraEnvironment: daemonEnvironment)
        XCTAssertTrue(FileManager.default.fileExists(atPath: cleanWorktreePath))
        // A second deferred cleanup whose worktree is deleted while no daemon runs.
        element("back-to-board-button").click()
        let goneTitle = "Missing worktree repository removal through API"
        let gone = try runCLI([
            "task", "create", "--title", goneTitle, "--prompt", "Fixture task description.",
            "--repo", fixture.alternate.path,
            "--root", fixture.custom.path,
        ])["result"] as? [String: Any]
        let goneID = try XCTUnwrap(gone?["id"] as? String)
        openTask(named: goneTitle)
        try completeCurrentTaskWithFixtureAnswers(taskTitle: goneTitle)
        let goneWorktreePath = try XCTUnwrap(repositoryRecord(taskID: goneID, repositoryPath: fixture.alternate.path)?["worktreePath"] as? String)
        let goneReservation = try ConversationTurnLockBarrier(dataDirectory: dataDirectory, taskID: goneID)
        var goneReservationReleased = false
        defer {
            if !goneReservationReleased { try? goneReservation.release() }
        }
        _ = try runCLI(["task", "repository", "remove", goneID, "--repo", fixture.alternate.path], extraEnvironment: daemonEnvironment)
        let lockDirectory = dataDirectory.appendingPathComponent("conversation-turn-locks", isDirectory: true)
        let goneIntents = {
            ((try? FileManager.default.contentsOfDirectory(atPath: lockDirectory.path)) ?? [])
                .filter { $0.hasPrefix(goneID + ".") && $0.hasSuffix(".repository-removal.json") }
        }
        XCTAssertEqual(goneIntents().count, 1, "The removal waiting for the turn should leave its cleanup intent.")
        let cleanupScheduled = try XCTUnwrap(diagnosticEvents().first {
            $0["event"] as? String == "workspace.repository.deferred_removal_scheduled"
                && $0["taskID"] as? String == cleanActiveID
        })
        let bridgePIDText = try XCTUnwrap(cleanupScheduled["processID"] as? String)
        let bridgePID = pid_t(try XCTUnwrap(Int32(bridgePIDText)))
        XCTAssertEqual(try daemonProcessID(environment: daemonEnvironment), Int(bridgePID), "The case's own daemon should have scheduled the cleanup.")
        XCTAssertNotEqual(try daemonProcessID(environment: ["PLAYHOUSE_BRIDGE_SERVICE_NAME": serviceName]), Int(bridgePID), "The daemon killed here must not be the runner's shared one.")
        if kill(bridgePID, SIGKILL) != 0 {
            XCTAssertEqual(errno, ESRCH, "The bridge service should either be killed here or already have exited.")
        }
        XCTAssertTrue(waitUntil({ kill(bridgePID, 0) != 0 && errno == ESRCH }, timeout: 5), "The isolated bridge service should exit before recovery is tested.")
        try FileManager.default.removeItem(atPath: goneWorktreePath)
        try cleanReservation.release()
        cleanReservationReleased = true
        try goneReservation.release()
        goneReservationReleased = true
        // A fresh daemon on the same service recovers the cleanup the killed one scheduled.
        _ = try runCLI(["task", "get", cleanActiveID], extraEnvironment: daemonEnvironment)
        XCTAssertTrue(waitUntil({ !FileManager.default.fileExists(atPath: cleanWorktreePath) }, timeout: 10),
                      "Deferred cleanup should remove an unchanged managed worktree after the turn releases.")
        // The cleanup whose worktree is gone drops its intent without running git, so no later request retries it.
        let goneEvents = { (name: String) in
            ((try? self.diagnosticEvents()) ?? []).filter { $0["event"] as? String == name && $0["taskID"] as? String == goneID }
        }
        XCTAssertTrue(waitUntil({ !goneEvents("workspace.repository.deferred_removal_worktree_missing").isEmpty }, timeout: 10),
                      "A deferred cleanup whose worktree is already gone should be cleared.")
        XCTAssertEqual(goneIntents(), [], "The cleared cleanup should leave no intent for later requests to retry.")
        _ = try runCLI(["task", "get", goneID], extraEnvironment: daemonEnvironment)
        XCTAssertEqual(goneEvents("workspace.repository.deferred_removal_failed").count, 0, "A missing worktree is not a failed cleanup.")
        XCTAssertEqual(goneEvents("workspace.repository.deferred_removal_worktree_missing").count, 1,
                       "The cleanup is cleared once, and a later request does not retry it.")

        element("back-to-board-button").click()
        let activeTitle = "Started repository removal through UI"
        let active = try runCLI([
            "task", "create", "--title", activeTitle, "--prompt", "Fixture task description.",
            "--repo", fixture.secondary.path,
            "--root", fixture.custom.path,
        ])["result"] as? [String: Any]
        let activeID = try XCTUnwrap(active?["id"] as? String)
        openTask(named: activeTitle)
        try completeCurrentTaskWithFixtureAnswers(taskTitle: activeTitle)
        let activeRecord = try XCTUnwrap(repositoryRecord(taskID: activeID, repositoryPath: fixture.secondary.path))
        let worktreePath = try XCTUnwrap(activeRecord["worktreePath"] as? String)
        let worktreeURL = URL(fileURLWithPath: worktreePath, isDirectory: true)
        let dirtyFile = worktreeURL.appendingPathComponent("repository-removal-dirty.txt")
        try Data("keep this worktree intact\n".utf8).write(to: dirtyFile)

        let removeButton = element("remove-conversation-repository-secondary")
        removeButton.click()
        XCTAssertTrue(element("codex-chat-error").waitToExist(timeout: 10), "Dirty worktree removal should report an error in the conversation.")
        XCTAssertTrue(element("codex-chat-error").label.contains("uncommitted changes"))
        XCTAssertEqual(try repositoryRecord(taskID: activeID, repositoryPath: fixture.secondary.path)?["worktreePath"] as? String, worktreePath)
        XCTAssertTrue(FileManager.default.fileExists(atPath: dirtyFile.path))

        try FileManager.default.removeItem(at: dirtyFile)
        XCTAssertTrue(removeButton.waitToExist(timeout: 5), "The repository can be removed after its worktree is clean.")
        let conversationReservation = try ConversationTurnLockBarrier(dataDirectory: dataDirectory, taskID: activeID)
        var conversationReservationReleased = false
        defer {
            if !conversationReservationReleased { try? conversationReservation.release() }
        }
        removeButton.click()
        Thread.sleep(forTimeInterval: 0.25)
        XCTAssertNil(
            try repositoryRecord(taskID: activeID, repositoryPath: fixture.secondary.path),
            "Active-conversation removal should detach the repository immediately while deferring worktree cleanup."
        )
        XCTAssertTrue(FileManager.default.fileExists(atPath: worktreePath))
        let inFlightURL = worktreeURL.appendingPathComponent("written-during-removal.txt")
        try Data("preserve edits made before the turn ended\n".utf8).write(to: inFlightURL)
        try conversationReservation.release()
        conversationReservationReleased = true
        XCTAssertTrue(waitUntil({
            guard let result = try? self.taskRecord(id: activeID),
                  let records = result["repositoryWorktrees"] as? [[String: Any]] else { return false }
            return records.isEmpty
        }, timeout: 10), "Repository removal should update the persisted task.")
        XCTAssertTrue(waitUntil({
            (try? self.diagnosticEvents().contains {
                $0["event"] as? String == "workspace.repository.deferred_removal_kept_dirty"
                    && $0["taskID"] as? String == activeID
            }) ?? false
        }, timeout: 10), "Deferred cleanup should report that active-turn edits were preserved.")
        XCTAssertTrue(FileManager.default.fileExists(atPath: inFlightURL.path), "Deferred cleanup must preserve active-turn edits.")
        let activeAfterRemoval = try XCTUnwrap(taskRecord(id: activeID))
        XCTAssertEqual(activeAfterRemoval["workspaceRoots"] as? [String], [fixture.custom.path])
        XCTAssertEqual(activeAfterRemoval["contextFolders"] as? [String], [fixture.custom.path])
        XCTAssertTrue(FileManager.default.fileExists(atPath: worktreePath), "Deferred cleanup must preserve the worktree containing active-turn edits.")

        element("back-to-board-button").click()
        let apiTitle = "Active API repository removal through UI"
        let apiTask = try runCLI(["task", "create", "--title", apiTitle, "--prompt", "Fixture task description.", "--repo", fixture.primary.path])["result"] as? [String: Any]
        let apiTaskID = try XCTUnwrap(apiTask?["id"] as? String)
        openTask(named: apiTitle)
        try completeCurrentTaskWithFixtureAnswers(taskTitle: apiTitle)
        let apiRecord = try XCTUnwrap(repositoryRecord(taskID: apiTaskID, repositoryPath: fixture.primary.path))
        let apiWorktreePath = try XCTUnwrap(apiRecord["worktreePath"] as? String)
        let apiReservation = try ConversationTurnLockBarrier(dataDirectory: dataDirectory, taskID: apiTaskID)
        var apiReservationReleased = false
        defer {
            if !apiReservationReleased { try? apiReservation.release() }
        }
        XCTAssertTrue(element("conversation-repository-badge-primary").waitToExist(timeout: 10), "The repository badge shows before its removal.")
        let removed = try runCLI(["task", "repository", "remove", apiTaskID, "--repo", fixture.primary.path])["result"] as? [String: Any]
        XCTAssertEqual((removed?["repositoryWorktrees"] as? [Any])?.count, 0)
        // Before the reservation below is released: the badge goes with the record, not with the worktree.
        XCTAssertTrue(waitUntil({ !self.element("conversation-repository-badge-primary").exists }, timeout: 5),
                      "API removal should immediately update the visible repository badges.")
        XCTAssertTrue(FileManager.default.fileExists(atPath: apiWorktreePath), "The active turn worktree must remain until its reservation releases.")
        try apiReservation.release()
        apiReservationReleased = true
        XCTAssertTrue(waitUntil({ !FileManager.default.fileExists(atPath: apiWorktreePath) }, timeout: 10), "API removal should clean up the worktree after the active reservation releases.")
    }
    // case-contract: test_task_delete_removes_task_and_later_lookup_is_not_found | The task context menu offers deletion. Pending repository tasks delete without confirmation and preserve the source repository; confirmed deletion removes the card from the board at once and waits briefly for a conversation-turn reservation another process holds; when that reservation stays held past the stop timeout the delete fails with a clear error and the task and its card come back, and with no turn to stop a task lock another process keeps holding fails the delete the same way after the lock timeout, recording the lock it waited for; clean started worktrees can be deleted; dirty started worktrees require confirmation, and canceling preserves the task and worktree. CLI delete-check derives and reports the confirmation requirement from saved task and worktree state without resuming the Codex thread; confirmed deletion removes the managed worktree. Deleting a task also removes its per-task preferences and any left by already-deleted tasks, while another task's preferences remain.
    func test_task_delete_removes_task_and_later_lookup_is_not_found() throws {
        codexFixtureExecutable = try makeCodexFixture(emptyQuestions: false).path
        // Left by a task deleted before per-task preference cleanup existed.
        let orphanedPreference = "playhouse.codex.goal-generation.\(UUID().uuidString)"
        try PropertyListSerialization.data(fromPropertyList: [orphanedPreference: "plan"], format: .binary, options: 0)
            .write(to: isolatedPreferencesFile)
        // The started task's reads look up its branch's pull request; keep that on the gh fixture.
        launchApp(defaultParent: fixture.parent.path, environmentOverrides: try makeGitHubStateFixture(expectedNumbers: []))

        let pendingTitle = "Pending delete"
        _ = try runCLI(["task", "create", "--title", pendingTitle, "--prompt", "Pending delete description.", "--repo", fixture.secondary.path])
        let pendingTask = try XCTUnwrap(taskRecord(named: pendingTitle))
        let pendingID = try XCTUnwrap(pendingTask["id"] as? String)
        let pendingRecord = try XCTUnwrap((pendingTask["repositoryWorktrees"] as? [[String: Any]])?.first)
        XCTAssertEqual(pendingRecord["isPending"] as? Bool, true)
        XCTAssertEqual(pendingRecord["worktreePath"] as? String, fixture.secondary.path)
        let promptedCheck = try runCLI(["task", "delete-check", pendingID])
        XCTAssertEqual((promptedCheck["result"] as? [String: Any])?["requiresConfirmation"] as? Bool, true, "A task with a saved prompt holds user content, so deleting it must confirm.")
        _ = try runCLI(["task", "prompt", pendingID, "--text", ""])
        let pendingCheck = try runCLI(["task", "delete-check", pendingID])
        XCTAssertEqual((pendingCheck["result"] as? [String: Any])?["requiresConfirmation"] as? Bool, false)
        let keptTitle = "Kept preferences"
        try createTaskFixture(title: keptTitle, roots: [fixture.custom.path])
        let keptID = try taskID(named: keptTitle)
        let pendingPreference = "conversationMode.\(pendingID.uppercased())"
        let keptPreference = "conversationMode.\(keptID.uppercased())"
        for title in [pendingTitle, keptTitle] {
            openTask(named: title)
            setPlanMode(true)
            element("back-to-board-button").click()
        }
        XCTAssertTrue(waitUntil({
            self.isolatedPreferenceKeys().isSuperset(of: [pendingPreference, keptPreference, orphanedPreference])
        }, timeout: 10), "Choosing a conversation mode should save it in the isolated preferences.")
        deleteTaskFromContextMenu(pendingTitle)
        XCTAssertTrue(element("confirm-delete-task-button").waitToExist(timeout: 5))
        let conversationReservation = try ConversationTurnLockBarrier(dataDirectory: dataDirectory, taskID: pendingID)
        var conversationReservationReleased = false
        defer {
            if !conversationReservationReleased { try? conversationReservation.release() }
        }
        element("confirm-delete-task-button").click()
        XCTAssertTrue(waitUntil({ !self.app.buttons[pendingTitle].exists }, timeout: 2), "The card should leave the board as soon as the delete is confirmed.")
        Thread.sleep(forTimeInterval: 0.25)
        XCTAssertEqual(try taskRecord(id: pendingID)?["id"] as? String, pendingID)
        attachAppWindowScreenshot(named: "Deleted card leaves the board while its delete waits")
        try conversationReservation.release()
        conversationReservationReleased = true
        var pendingDeleteEvent: [String: Any]?
        XCTAssertTrue(waitUntil({
            guard let events = try? self.diagnosticEvents() else { return false }
            pendingDeleteEvent = events.first {
                $0["event"] as? String == "task.delete.succeeded" && $0["taskID"] as? String == pendingID
            }
            return pendingDeleteEvent != nil
        }, timeout: 5), "Deleting a task through the visible menu should leave a persistent diagnostic event.")
        let pendingDeleteEventValue = try XCTUnwrap(pendingDeleteEvent)
        XCTAssertEqual(pendingDeleteEventValue["taskStatus"] as? String, "Backlog")
        XCTAssertNotNil(pendingDeleteEventValue["processID"] as? String)
        XCTAssertNotNil(pendingDeleteEventValue["storePath"] as? String)
        assertCLIError(try runCLI(["task", "get", pendingID], expectedStatus: 3), code: "not_found")
        XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.secondary.path), "Deleting a pending task must preserve its source repository.")
        XCTAssertTrue(waitUntil({
            let keys = self.isolatedPreferenceKeys()
            return !keys.contains(pendingPreference) && !keys.contains(orphanedPreference)
        }, timeout: 10), "Deleting a task must remove its preferences and those left by already-deleted tasks.")
        XCTAssertTrue(isolatedPreferenceKeys().contains(keptPreference), "Another task's preferences must survive a delete.")
        // A reservation another process keeps holding fails the delete after the stop timeout
        // with a visible error, and the card comes back.
        let heldReservation = try ConversationTurnLockBarrier(dataDirectory: dataDirectory, taskID: keptID)
        var heldReservationReleased = false
        defer { if !heldReservationReleased { try? heldReservation.release() } }
        deleteTaskFromContextMenu(keptTitle)
        XCTAssertTrue(element("confirm-delete-task-button").waitToExist(timeout: 5))
        element("confirm-delete-task-button").click()
        XCTAssertTrue(waitUntil({ !self.app.buttons[keptTitle].exists }, timeout: 2), "The card should leave the board while its delete runs.")
        let deleteError = element("dismiss-delete-error-button")
        XCTAssertTrue(deleteError.waitToExist(timeout: 25), "A delete that can't stop the turn should fail visibly instead of hanging.")
        XCTAssertTrue(element(containingAccessibilityText: "wasn't deleted").exists, app.debugDescription)
        attachAppWindowScreenshot(named: "Delete that couldn't stop the turn reports an error")
        deleteError.click()
        XCTAssertTrue(app.buttons[keptTitle].waitToExist(timeout: 5), "The card comes back when its delete fails.")
        attachAppWindowScreenshot(named: "Card back on the board after its delete failed")
        XCTAssertEqual(try taskRecord(id: keptID)?["id"] as? String, keptID)
        try heldReservation.release()
        heldReservationReleased = true
        // With no turn to stop, a task lock another process keeps holding fails the delete after
        // the lock timeout, again with a visible error and the card back.
        let heldOperation = try TaskOperationLockBarrier(dataDirectory: dataDirectory, taskID: keptID)
        var heldOperationReleased = false
        defer { if !heldOperationReleased { try? heldOperation.release() } }
        deleteTaskFromContextMenu(keptTitle)
        XCTAssertTrue(element("confirm-delete-task-button").waitToExist(timeout: 5))
        element("confirm-delete-task-button").click()
        XCTAssertTrue(waitUntil({ !self.app.buttons[keptTitle].exists }, timeout: 2), "The card should leave the board while its delete runs.")
        let lockError = element("dismiss-delete-error-button")
        XCTAssertTrue(lockError.waitToExist(timeout: 25), "A delete that times out on a task lock should fail visibly instead of hanging.")
        XCTAssertTrue(element(containingAccessibilityText: "didn't finish within").exists, app.debugDescription)
        lockError.click()
        XCTAssertTrue(app.buttons[keptTitle].waitToExist(timeout: 5), "The card comes back when its delete times out.")
        XCTAssertTrue(try diagnosticEvents().contains {
            $0["event"] as? String == "task.delete.failed" && $0["taskID"] as? String == keptID
                && $0["phase"] as? String == "lock-wait" && $0["lock"] as? String == "task-operation"
        }, "A delete that timed out on a lock is recorded with the lock it waited for.")
        try heldOperation.release()
        heldOperationReleased = true
        XCTAssertEqual((try runCLI(["task", "delete", keptID])["result"] as? [String: Any])?["deleted"] as? Bool, true)
        XCTAssertTrue(waitUntil({ !self.isolatedPreferenceKeys().contains(keptPreference) }, timeout: 10))

        let cleanTitle = "Clean delete \(String(UUID().uuidString.prefix(8)).lowercased())"
        _ = try runCLI(["task", "create", "--title", cleanTitle, "--prompt", "Fixture task description.", "--repo", fixture.primary.path])
        openTask(named: cleanTitle)
        try completeCurrentTaskWithFixtureAnswers(taskTitle: cleanTitle)
        element("back-to-board-button").click()
        let cleanTask = try XCTUnwrap(taskRecord(named: cleanTitle))
        let cleanID = try XCTUnwrap(cleanTask["id"] as? String)
        let cleanRecord = try XCTUnwrap((cleanTask["repositoryWorktrees"] as? [[String: Any]])?.first)
        let cleanPath = try XCTUnwrap(cleanRecord["worktreePath"] as? String)
        XCTAssertEqual(cleanRecord["isPending"] as? Bool, false)
        XCTAssertTrue(FileManager.default.fileExists(atPath: cleanPath))
        XCTAssertEqual(try runGitOutput(URL(fileURLWithPath: cleanPath), "status", "--porcelain").trimmingCharacters(in: .whitespacesAndNewlines), "")
        let cleanThreadID = try XCTUnwrap(cleanTask["codexThreadID"] as? String)
        let resumeEventsBeforeDeleteCheck = try diagnosticEvents().filter {
            $0["event"] as? String == "codex.thread.resume_started" && $0["threadID"] as? String == cleanThreadID
        }.count
        let cleanCheck = try runCLI(["task", "delete-check", cleanID])
        XCTAssertEqual((cleanCheck["result"] as? [String: Any])?["requiresConfirmation"] as? Bool, true)
        let resumeEventsAfterDeleteCheck = try diagnosticEvents().filter {
            $0["event"] as? String == "codex.thread.resume_started" && $0["threadID"] as? String == cleanThreadID
        }.count
        XCTAssertEqual(resumeEventsAfterDeleteCheck, resumeEventsBeforeDeleteCheck, "Delete-check must not resume a conversation thread already owned by the app.")
        deleteTaskFromContextMenu(cleanTitle)
        let cleanConfirmation = element("confirm-delete-task-button")
        XCTAssertTrue(cleanConfirmation.waitToExist(timeout: 5))
        cleanConfirmation.click()
        XCTAssertTrue(waitUntil({
            (try? self.diagnosticEvents().contains {
                $0["event"] as? String == "task.delete.succeeded" && $0["taskID"] as? String == cleanID
            }) ?? false
        }, timeout: 20), "The app should finish the confirmed delete and record success before the worktree check.")
        assertCLIError(try runCLI(["task", "get", cleanID], expectedStatus: 3), code: "not_found")
        XCTAssertTrue(waitUntil({ !FileManager.default.fileExists(atPath: cleanPath) }, timeout: 10), "Deleting a clean started task must remove its managed worktree before the task record disappears.")

        let dirtyTitle = "Dirty delete \(String(UUID().uuidString.prefix(8)).lowercased())"
        _ = try runCLI(["task", "create", "--title", dirtyTitle, "--prompt", "Fixture task description.", "--repo", fixture.primary.path])
        let dirtyID = try taskID(named: dirtyTitle)
        openTask(named: dirtyTitle)
        try completeCurrentTaskWithFixtureAnswers(taskTitle: dirtyTitle, prompt: "Prepare a task for deletion.")
        XCTAssertEqual(try taskRecord(id: dirtyID)?["status"] as? String, "Review")
        element("back-to-board-button").click()
        let dirtyTask = try XCTUnwrap(taskRecord(id: dirtyID))
        let dirtyRecord = try XCTUnwrap((dirtyTask["repositoryWorktrees"] as? [[String: Any]])?.first)
        let dirtyPath = try XCTUnwrap(dirtyRecord["worktreePath"] as? String)
        XCTAssertTrue(FileManager.default.fileExists(atPath: dirtyPath))
        try "unsaved work\n".write(to: URL(fileURLWithPath: dirtyPath).appendingPathComponent("trash-test.txt"), atomically: true, encoding: .utf8)
        let dirtyCheck = try runCLI(["task", "delete-check", dirtyID])
        XCTAssertEqual((dirtyCheck["result"] as? [String: Any])?["requiresConfirmation"] as? Bool, true)

        deleteTaskFromContextMenu(dirtyTitle)
        let cancel = element("cancel-delete-task-button")
        XCTAssertTrue(cancel.waitToExist(timeout: 5), "Dirty work dropped on trash must require confirmation.")
        cancel.click()
        XCTAssertTrue(app.buttons[dirtyTitle].exists, "Canceling deletion must preserve the task.")
        XCTAssertTrue(FileManager.default.fileExists(atPath: dirtyPath), "Canceling deletion must preserve the worktree.")

        deleteTaskFromContextMenu(dirtyTitle)
        let confirmation = element("confirm-delete-task-button")
        XCTAssertTrue(confirmation.waitToExist(timeout: 5))
        confirmation.click()
        XCTAssertTrue(waitUntil({
            (try? self.diagnosticEvents().contains {
                $0["event"] as? String == "task.delete.succeeded" && $0["taskID"] as? String == dirtyID
            }) ?? false
        }, timeout: 20), "The app should finish the confirmed delete and record success before the worktree check.")
        XCTAssertFalse(FileManager.default.fileExists(atPath: dirtyPath), "Confirmed deletion must remove the dirty managed worktree.")
        assertCLIError(try runCLI(["task", "get", dirtyID], expectedStatus: 3), code: "not_found")
        XCTAssertEqual(try tasksFromBoardList().count, 0)
        attachScreenshot(named: "Deleted task removed from the board")
    }
    // case-contract: test_claude_delete_stops_live_turn_immediately | Deleting a task whose Claude turn waits on an AskUserQuestion, and one whose Claude turn is running and ignores its interrupt, removes the task within seconds instead of waiting for the agent: the delete declines the pending question, which ends that turn without force, asks Claude to interrupt a running turn, and force-stops the Claude Code process when the turn hasn't ended within the interrupt timeout, and records task.delete.stopping_turn, task.delete.turn_force_killed and task.delete.turn_stopped. Afterwards the Claude process is gone, the turn reservation is free, the task's worktree is removed, the daemon no longer reports the turn live, the stopped send ends, and no transcript rows come back. A follow-up queued behind the running turn is removed with the task and never runs, and a send waiting for that turn fails with task_deleting instead of starting a turn. A second delete sent while the first runs shares its result and a later one reports not found. In the window the card leaves the board as soon as the delete is confirmed, and no error appears.
    func test_claude_delete_stops_live_turn_immediately() throws {
        try exerciseDeleteDuringLiveTurns(provider: "claude")
    }
    // case-contract: test_codex_delete_stops_live_turn_immediately | Deleting a task whose Codex turn waits on a blocking question, and one whose Codex turn is running and ignores its turn/interrupt, removes the task within seconds instead of waiting for the agent: the delete declines the pending question, which ends that turn without force, asks Codex to interrupt a running turn, and, when the turn hasn't ended within the interrupt timeout, fails the turn in Playhouse without waiting for the shared app-server, and records task.delete.stopping_turn, task.delete.turn_force_killed and task.delete.turn_stopped. Afterwards the turn reservation is free, the task's worktree is removed, the daemon no longer reports the turn live, the stopped send ends, and no transcript rows come back, even after the app-server ends the stopped turn. A follow-up queued behind the running turn is removed with the task and never runs, and a send waiting for that turn fails with task_deleting instead of starting a turn. A second delete sent while the first runs shares its result and a later one reports not found. In the window the card leaves the board as soon as the delete is confirmed, and no error appears.
    func test_codex_delete_stops_live_turn_immediately() throws {
        try exerciseDeleteDuringLiveTurns(provider: "codex")
    }
    // case-contract: test_task_delete_reports_real_worktree_failure_and_allows_retry | A real worktree-removal failure records the task title and task, thread, process, phase, and underlying error details, including bounded NSError user-info keys and values, without recording conversation text; the failed task and worktree remain available and deletion succeeds after the repository is restored.
    func test_task_delete_reports_real_worktree_failure_and_allows_retry() throws {
        codexFixtureExecutable = try makeCodexFixture(emptyQuestions: false).path
        launchApp(defaultParent: fixture.parent.path)

        let brokenRepository = dataDirectory.appendingPathComponent("delete-failure-repository", isDirectory: true)
        try FileManager.default.createDirectory(at: brokenRepository, withIntermediateDirectories: true)
        try runGit(brokenRepository, "init", "--initial-branch=main")
        try runGit(brokenRepository, "config", "user.name", "Playhouse UI Test")
        try runGit(brokenRepository, "config", "user.email", "playhouse-ui-test@example.invalid")
        try "owned diagnostic fixture\n".write(
            to: brokenRepository.appendingPathComponent("README.md"), atomically: true, encoding: .utf8
        )
        try runGit(brokenRepository, "add", "README.md")
        try runGit(brokenRepository, "commit", "-m", "Baseline")
        let failureTitle = "PRIVATE_DELETE_TITLE_\(String(UUID().uuidString.prefix(8)))"
        let failurePrompt = "PRIVATE_CONVERSATION_TEXT_\(String(UUID().uuidString.prefix(8)))"
        _ = try runCLI(["task", "create", "--title", failureTitle, "--prompt", "Fixture task description.", "--repo", brokenRepository.path])
        openTask(named: failureTitle)
        try completeCurrentTaskWithFixtureAnswers(taskTitle: failureTitle, prompt: failurePrompt)
        element("back-to-board-button").click()
        let failureTask = try XCTUnwrap(taskRecord(named: failureTitle))
        let failureID = try XCTUnwrap(failureTask["id"] as? String)
        let failureRecord = try XCTUnwrap((failureTask["repositoryWorktrees"] as? [[String: Any]])?.first)
        let failureWorktree = try XCTUnwrap(failureRecord["worktreePath"] as? String)
        let movedRepository = dataDirectory.appendingPathComponent("delete-failure-repository-restored-after-error", isDirectory: true)
        try FileManager.default.moveItem(at: brokenRepository, to: movedRepository)
        deleteTaskFromContextMenu(failureTitle)
        XCTAssertTrue(element("confirm-delete-task-button").waitToExist(timeout: 5))
        element("confirm-delete-task-button").click()
        let saveErrorAlert = app.sheets.firstMatch
        XCTAssertTrue(saveErrorAlert.waitToExist(timeout: 10), "A worktree-removal failure should be visible to the user.")
        XCTAssertTrue(element(containingAccessibilityText: "Diagnostics.jsonl").waitToExist(timeout: 5), app.debugDescription)
        let failureLog = try String(contentsOf: dataDirectory.appendingPathComponent("Diagnostics.jsonl"), encoding: .utf8)
        let failureEvents = try failureLog.split(whereSeparator: \.isNewline).compactMap {
            try JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any]
        }
        let failedDelete = try XCTUnwrap(failureEvents.first {
            $0["event"] as? String == "task.delete.failed" && $0["taskID"] as? String == failureID
        })
        XCTAssertEqual(failedDelete["phase"] as? String, "worktree-removal")
        XCTAssertEqual(failedDelete["taskStatus"] as? String, "Review")
        XCTAssertTrue((failedDelete["threadID"] as? String)?.isEmpty == false)
        XCTAssertNotNil(failedDelete["clientPID"] as? String)
        XCTAssertNotNil(failedDelete["codexPID"] as? String)
        XCTAssertNotNil(failedDelete["error0Domain"] as? String)
        XCTAssertNotNil(failedDelete["error0Code"] as? String)
        XCTAssertNotNil(failedDelete["error0UserInfoKeys"] as? String)
        XCTAssertNotNil(failedDelete["error0UserInfoKeyCount"] as? String)
        XCTAssertNotNil(failedDelete["error0UserInfo"] as? String)
        XCTAssertTrue(failureLog.contains(failureTitle), "Diagnostics should record the task title to help identify the affected task.")
        XCTAssertFalse(failureLog.contains(failurePrompt), "Diagnostics must not record conversation text.")
        XCTAssertTrue(FileManager.default.fileExists(atPath: failureWorktree), "A failed deletion must preserve the worktree for retry.")
        XCTAssertEqual(try taskRecord(id: failureID)?["id"] as? String, failureID, "A failed deletion must preserve the task for retry.")
        saveErrorAlert.buttons["OK"].click()
        try FileManager.default.moveItem(at: movedRepository, to: brokenRepository)
        deleteTaskFromContextMenu(failureTitle)
        XCTAssertTrue(element("confirm-delete-task-button").waitToExist(timeout: 5))
        element("confirm-delete-task-button").click()
        XCTAssertTrue(waitUntil({
            (try? self.diagnosticEvents().contains {
                $0["event"] as? String == "task.delete.succeeded" && $0["taskID"] as? String == failureID
            }) ?? false
        }, timeout: 20), "Restoring the repository should allow the retry to complete and record success.")
        XCTAssertFalse(FileManager.default.fileExists(atPath: failureWorktree), "Restoring the repository should allow deletion to be retried.")
        assertCLIError(try runCLI(["task", "get", failureID], expectedStatus: 3), code: "not_found")
        XCTAssertEqual(try tasksFromBoardList().count, 0)
        attachScreenshot(named: "Failed task deletion can be retried after repository recovery")
    }
    // case-contract: test_whole_screen_appearance | Dark and light appearance persist through the settings manager; an invalid appearance is refused without changing the saved theme, and an open window follows a saved change by itself. In both themes the app shows the same fixture on the board, in a task conversation and in standalone chat, and opens the Skills page, task repository popover, Settings, its Theme menu and its folder chooser; Settings labels its Theme pop-up from the far, leading edge of the pop-up's row and draws the on Sounds switch in the accent color. The Skills, Rules, and MCP tabs fit on one line. The board card has one 14-point inset. Text keeps macOS's line breaks, so the card title Document the export options and the sidebar's Monitors entry each fit on one line, and a card shows the creation date the CLI reports as a medium date in the user's locale, US English when none is set. In dark appearance it then seeds the shared board of the screen fixtures, a task in every column with an open epic, two labels and long titles, whose labels, open epic and daily and weekly schedules persist through the CLI, and shows that board, whose New Task bezel takes the board's tint (the workspace's #007ACC, not the system accent), the Done archive, the Scheduled Tasks popover empty and with both schedules, the Monitors popover, the task card menu, the Rename and Labels sheets, the Add to Epic picker, the Token Stats modal, the Plugins and Debug menus, the Chat row's hover hint Open the standalone chat (⇧⌘C, Shift+Ctrl+C on Linux), a Claude transcript's pending question and, once answered, the transcript from its first message with the markdown answer and inline tool calls, a running turn's Stop button with its glyph centered, New Task, whose closed provider pull-down is drawn in the board's tint, with its provider and model pickers, the Plugin Catalog and the Skills page's Rules and MCP tabs. Every menu, popover and hover hint is drawn with nothing black around its shape, the Scheduled Tasks popover points at its row with an arrow outlined like its border, the task card menu opens with its top leading corner at the pointer and each row leads with its icon before a title read from the leading edge; the Plugins and Debug menus open below their titles with their whole width on the screen (inside the window on Linux, which opens them from its app bar), the Plugins menu's Add Plugin Mode and Plugin Catalog titles start at one inset, and every built-in plugin row (Changes, Pull request mode, Pull requests, Agents info, Scheduled Tasks, Built-in Commands) leads with the icon plugin list reports, each one the app bundles a Linux glyph for; and the Chat row's hover hint opens just below the pointer with its leading edge a little before it, inside the window's leading edge. The desktop's own theme changes none of this: the Plugins and Debug menus' titles share one height, drawn in the appearance's label color on Linux, whose app bar draws them, and on Linux, under a desktop GTK theme unlike GTK's own, the board, Settings, its Theme menu and the repository popover show none of the theme's colors. The Done archive offers no pull request for a done task without a repository, a task given a repeating schedule leaves the board and its epic, and the Scheduled Tasks popover shows each next run on the 24-hour clock, as its rule does.
    func test_whole_screen_appearance() throws {
        // Both themes navigate eight screens, then dark shows every other screen, modal and menu.
        executionTimeAllowance = 600
        let claude = try installClaudeFixtureExecutable(named: "claude-fixture-screens")
        launchApp(defaultParent: fixture.parent.path)
        let title = "Review import performance"
        _ = try runCLI(["task", "create", "--title", title, "--prompt", "Fixture task description.", "--repo", fixture.primary.path])
        try createTaskFixture(title: "Document the export options", roots: [])
        let window = app.windows["main"]
        XCTAssertTrue(window.exists)
        // The reference run uses Tart's larger display. The regular UI suite still exercises
        // the same surfaces at its own window size; its captures aren't exported as references.
        let referenceSize = CGSize(width: 1680, height: 900)
        let screen = NSScreen.main?.frame.size ?? .zero
        let isReferenceDisplay = screen.width >= 1880 && screen.height >= 1100
        if isReferenceDisplay {
            let frame = window.frame
            let titleBar = window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.02))
            // AppKit fits the repository popover to the display. Align the window to that
            // same edge so the popover stays inside the reference capture.
            let left = screen.width - referenceSize.width
            titleBar.press(forDuration: 0.2, thenDragTo: titleBar.withOffset(CGVector(dx: left - frame.minX, dy: 100 - frame.minY)))
            let corner = window.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 1))
                .withOffset(CGVector(dx: -2, dy: -2))
            corner.press(forDuration: 0.2, thenDragTo: corner.withOffset(CGVector(dx: referenceSize.width - frame.width, dy: referenceSize.height - frame.height)))
        }

        func capture(_ surface: String, _ theme: String) {
            guard isReferenceDisplay else { return }
            XCTAssertEqual(window.frame.size, referenceSize)
            attachScreenshot(named: "screen-\(surface)-\(theme)", within: window)
        }
        /// Saves the theme and opens Settings once the app shows it.
        func applyTheme(_ theme: String) throws -> XCUIElement {
            _ = try runCLI(["settings", "set-appearance", theme])
            app.typeKey(",", modifierFlags: .command)
            XCTAssertTrue(settingsWindow.waitToExist(timeout: 10))
            let picker = element("appearance-picker")
            XCTAssertTrue(waitUntil({ (picker.value as? String)?.lowercased() == theme }, timeout: 10))
            return picker
        }

        /// Text keeps one line where the system font's metrics give it one (the bundled font on
        /// Linux), and a card shows its creation date as a medium date in the user's locale.
        func assertLineBreaksAndDate() throws {
            let documentID = try taskID(named: "Document the export options")
            let documentTitle = element("task-title-\(documentID)")
            XCTAssertTrue(documentTitle.waitToExist(timeout: 5))
            XCTAssertLessThanOrEqual(documentTitle.frame.height, 24, "The card title Document the export options fits on one line.")
            let monitors = element("monitors-sidebar")
            XCTAssertTrue(monitors.waitToExist(timeout: 5))
            XCTAssertLessThanOrEqual(monitors.frame.height, 40, "The sidebar's Monitors entry fits on one line.")
            let createdAt = try XCTUnwrap((try taskRecord(id: documentID)?["createdAt"] as? String)
                .flatMap { ISO8601DateFormatter().date(from: $0) }, "The task records when it was created.")
            XCTAssertEqual(pluginText(element("task-created-time-\(documentID)")), createdAt.formatted(date: .abbreviated, time: .omitted),
                           "The card shows its creation date as a medium date.")
        }

        for theme in ["dark", "light"] {
            let picker = try applyTheme(theme)
            // Settings remembers the scroll needed to reach Choose Folder in the previous theme.
            let form = element("workspace-settings-general-form")
            for _ in 0..<6 {
                guard !picker.isHittable else { break }
                form.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
                    .scroll(byDeltaX: 0, deltaY: 700)
            }
            XCTAssertTrue(picker.isHittable)
            // The Theme row: its label at the leading edge, the pop-up at the trailing one, and the
            // on Sounds switch in the accent color.
            let themeLabel = settingsWindow.staticTexts["Theme"]
            XCTAssertTrue(themeLabel.waitToExist(timeout: 5), "The Theme row is labelled.")
            XCTAssertLessThan(themeLabel.frame.maxX, picker.frame.minX, "Theme labels the pop-up from its leading side.")
            XCTAssertEqual(themeLabel.frame.midY, picker.frame.midY, accuracy: 6, "Theme and its pop-up share a row.")
            XCTAssertGreaterThan(picker.frame.minX - themeLabel.frame.maxX, 150, "Theme and its pop-up sit at the row's two edges.")
            XCTAssertGreaterThan(accentShare(of: element("status-sounds-toggle")), 0.02, "The on Sounds switch is drawn in the accent color.")
            capture("settings", theme)
            picker.click()
            let otherTheme = theme == "dark" ? "Light" : "Dark"
            XCTAssertTrue(settingsWindow.menuItems[otherTheme].waitToExist(timeout: 2) || settingsWindow.buttons[otherTheme].exists)
            capture("theme-menu", theme)
            app.typeKey(.escape, modifierFlags: [])
            element("choose-default-parent-folder-button").click()
            XCTAssertTrue(openFolderPanel.waitToExist(timeout: 10))
            XCTAssertTrue(waitForStableFrame(openFolderPanel))
            capture("settings-folder-sheet", theme)
            openFolderPanel.buttons["Cancel"].click()
            XCTAssertTrue(waitForDisappearance(openFolderPanel, timeout: 10))
            app.typeKey("w", modifierFlags: .command)
            XCTAssertTrue(waitForDisappearance(settingsWindow, timeout: 10))
            let taskID = try taskID(named: title)
            let card = element("task-card-\(taskID)")
            XCTAssertTrue(waitForStableFrame(card))
            let cardTitle = element("task-title-\(taskID)")
            XCTAssertTrue(cardTitle.waitToExist(timeout: 5))
            XCTAssertEqual(cardTitle.frame.minX - card.frame.minX, 14, accuracy: 2, "The task title has one card inset.")
            let canvas = element("board-columns-scroll-view")
            XCTAssertTrue(canvas.waitToExist(timeout: 5))
            let gray = theme == "dark" ? 30 : 255
            // AppKit's device RGB sampler reads Tart's dark 30 as 40. White stays 255.
            let accuracy = theme == "dark" ? 16 : 8
            assertPixel(canvas.screenshot().image, normalizedX: 0.02, normalizedY: 0.5,
                        rgb: (gray, gray, gray), accuracy: accuracy)
            capture("board", theme)
            try assertLineBreaksAndDate()

            openTask(named: title)
            XCTAssertTrue(waitForStableFrame(element("message-composer")))
            capture("task-conversation", theme)
            let repository = element("conversation-repository-badge-primary")
            XCTAssertTrue(repository.waitToExist(timeout: 10))
            repository.click()
            let branchFrom = element("conversation-repository-branch-from-value")
            XCTAssertTrue(waitUntil({ branchFrom.exists && self.accessibleLabelOrValue(of: branchFrom) == "main" }, timeout: 10))
            capture("repository-popover", theme)
            app.typeKey(.escape, modifierFlags: [])
            XCTAssertTrue(waitForDisappearance(branchFrom))
            openSkillsPage()
            let kinds = element("skills-kind-picker")
            XCTAssertTrue(waitForStableFrame(kinds))
            XCTAssertLessThanOrEqual(kinds.frame.height, 34, "The Skills, Rules, and MCP labels fit on one line.")
            capture("skills", theme)
            element("skills-back-button").click()
            XCTAssertTrue(waitForDisappearance(element("skills-page")))
            element("back-to-board-button").click()
            XCTAssertTrue(element("board-title").waitToExist(timeout: 10))
            XCTAssertEqual((try runCLI(["settings", "get"])["result"] as? [String: Any])?["appearance"] as? String, theme)
        }

        // Opening the chat grows the window by the main sidebar and the chat, and closing it keeps
        // that width (see the standalone chat case). On a display narrower than that, the grown
        // window puts the task header's controls past the screen's edge, so each theme shows the
        // chat only after both have shown every other surface.
        for theme in ["dark", "light"] {
            _ = try applyTheme(theme)
            app.typeKey("w", modifierFlags: .command)
            XCTAssertTrue(waitForDisappearance(settingsWindow, timeout: 10))
            element("chat-sidebar-button").click()
            XCTAssertTrue(waitForStableFrame(element("chat-sidebar"), timeout: 10))
            capture("standalone-chat", theme)
            element("chat-sidebar-button").click()
            XCTAssertTrue(waitForDisappearance(element("chat-sidebar")))
            XCTAssertEqual((try runCLI(["settings", "get"])["result"] as? [String: Any])?["appearance"] as? String, theme)
        }

        _ = try applyTheme("dark")
        app.typeKey("w", modifierFlags: .command)
        XCTAssertTrue(waitForDisappearance(settingsWindow, timeout: 10))
        /// Crops one element, menu or tooltip out of the screen at its own size, without the window.
        func captureElement(_ name: String, _ frame: CGRect) {
            guard isReferenceDisplay else { return }
            attachScreenshot(named: "\(name)-dark", frame: frame)
        }
        try captureScreenFixtures(claude: claude, capture: { capture($0, "dark") }, captureElement: captureElement)
    }

    /// A menu's, popover's or help tag's pixels in the screen rectangle `frame`, one sample per
    /// point, as the GTK case's `popupPixels`: the brightest channel at its corners (a point in,
    /// outside its rounded corners),
    /// for each band (a screen row range), where its runs of ink start, in points from its leading
    /// edge, and its brightest channel anywhere. Ink is what differs from the popup's background
    /// 4 points in.
    private func popupPixels(_ frame: CGRect, bands: [(CGFloat, CGFloat)] = []) -> (corners: [Int], runs: [[Int]], peak: Int) {
        guard let image = regionImage(of: XCUIScreen.main.screenshot(), frames: [frame], padding: 0)?
            .cgImage(forProposedRect: nil, context: nil, hints: nil), frame.width >= 4, frame.height >= 4 else { return ([], [], 0) }
        let bitmap = NSBitmapImageRep(cgImage: image)
        let scale = CGFloat(image.width) / frame.width
        let width = Int(frame.width), height = Int(frame.height)
        func rgb(_ x: Int, _ y: Int) -> (Int, Int, Int) {
            let px = min(image.width - 1, Int((CGFloat(x) + 0.5) * scale)), py = min(image.height - 1, Int((CGFloat(y) + 0.5) * scale))
            guard let color = bitmap.colorAt(x: px, y: py)?.usingColorSpace(.deviceRGB) else { return (0, 0, 0) }
            return (Int(color.redComponent * 255), Int(color.greenComponent * 255), Int(color.blueComponent * 255))
        }
        let corners = [(1, 1), (width - 2, 1), (1, height - 2), (width - 2, height - 2)].map { point -> Int in
            let pixel = rgb(point.0, point.1)
            return max(pixel.0, pixel.1, pixel.2)
        }
        let runs = bands.map { band -> [Int] in
            let top = max(0, Int(band.0 - frame.minY)), bottom = min(height, Int(band.1 - frame.minY))
            guard top < bottom else { return [] }
            let background = rgb(4, (top + bottom) / 2)
            // The popup's outer 3 points are its border, not its content.
            let ink = (0..<width).map { x in
                (3..<(width - 3)).contains(x) && (top..<bottom).contains { y in
                    let pixel = rgb(x, y)
                    return max(abs(pixel.0 - background.0), abs(pixel.1 - background.1), abs(pixel.2 - background.2)) > 48
                }
            }
            return (0..<width).filter { ink[$0] && ($0 == 0 || !ink[$0 - 1]) }
        }
        let peak = (0..<height).flatMap { y in (0..<width).map { x in rgb(x, y) } }.map { max($0.0, $0.1, $0.2) }.max() ?? 0
        return (corners, runs, peak)
    }

    /// No corner of a menu, popover or help tag is black: outside its rounded shape it shows what
    /// lies behind it, where GTK without a compositor draws black unless the popup is cut to its outline.
    private func assertNoBlackCorners(_ corners: [Int], _ popup: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(!corners.isEmpty && corners.allSatisfy { $0 >= 12 }, "\(popup) draws nothing black around its shape: corners \(corners)", file: file, line: line)
    }

    /// The screens, modals and menus `test_whole_screen_appearance` shows in dark appearance only,
    /// on the shared board fixture of `scripts/screen-snapshots/fixtures.json`: the Linux case
    /// seeds and visits the same ones in the same order. `capture` takes the window and what is
    /// presented over it; `captureElement` crops one element, menu or tooltip.
    private func captureScreenFixtures(claude: URL, capture: (String) -> Void, captureElement: (String, CGRect) -> Void) throws {
        func seed(_ title: String) throws -> String {
            try createTaskFixture(title: title, roots: [])
            return try taskID(named: title)
        }
        func rightClickCard(_ id: String, opening item: String) -> XCUIElement {
            app.windows["main"].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.02)).hover()
            element("task-card-\(id)").rightClick()
            let row = app.menuItems[item]
            XCTAssertTrue(row.waitToExist(timeout: 5), "The task card menu offers \(item).")
            return row
        }
        func settle() {
            app.windows["main"].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.02)).hover()
            Thread.sleep(forTimeInterval: 0.5)
        }
        // A board with a task in every column, an open epic, labels and long titles.
        let longTitle = try seed("Migrate the settings storage to the new schema and keep every saved preference readable by older builds")
        let shortcuts = try seed("Add keyboard shortcuts for column navigation")
        let illustration = try seed("Polish the empty board illustration")
        let profile = try seed("Profile the transcript renderer")
        let cache = try seed("Cache repository suggestions per folder")
        let wording = try seed("Confirm the release notes wording")
        let resize = try seed("Fix the flaky sidebar resize")
        let spacing = try seed("Tighten the composer's line height and spacing so long drafts scroll without jumping")
        let colors = try seed("Ship the label colors")
        try seedTaskStatus("In Progress", taskIDs: [profile, cache])
        try seedTaskStatus("Waiting Response", taskIDs: [wording])
        try seedTaskStatus("Review", taskIDs: [resize, spacing])
        try seedTaskStatus("Done", taskIDs: [colors])
        _ = try runCLI(["label", "create", "--name", "Storage", "--task", longTitle, "--task", profile])
        _ = try runCLI(["label", "create", "--name", "Needs design", "--task", illustration, "--task", spacing])
        let epic = try XCTUnwrap((try runCLI(["epic", "create", "--title", "Board polish", "--task", shortcuts, "--task", illustration])["result"] as? [String: Any])?["id"] as? String)
        _ = try runCLI(["epic", "expand", epic])
        let card = element("task-card-\(profile)")
        XCTAssertTrue(card.waitToExist(timeout: 10))
        // Back in dark appearance, as the board's canvas shows (see the theme loop for the accuracy).
        assertPixel(element("board-columns-scroll-view").screenshot().image, normalizedX: 0.02, normalizedY: 0.5, rgb: (30, 30, 30), accuracy: 16)
        XCTAssertTrue(element("epic-progress-\(epic)").waitToExist(timeout: 10), "The open epic heads its tasks with its progress.")
        XCTAssertTrue(element("task-label-tag-\(spacing.uppercased())-0").waitToExist(timeout: 10), "The labels tag their cards.")
        XCTAssertTrue(waitForStableFrame(card))
        let window = app.windows["main"]
        let screen = NSScreen.main?.frame.size ?? .zero
        if window.frame.maxX > screen.width {
            // The chat the theme loop opened grew the window past the suite's smaller display, and
            // closing it kept that width, which puts New Task off screen where it can't be
            // captured. The resize corner is off screen too, so slide the window left until the
            // corner shows, narrow it from there and slide it back. (The reference display's
            // window is already sized to fit.)
            let overflow = window.frame.maxX - (screen.width - 8)
            let titleBar = window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.02))
            titleBar.press(forDuration: 0.2, thenDragTo: titleBar.withOffset(CGVector(dx: -overflow, dy: 0)))
            let corner = window.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 1)).withOffset(CGVector(dx: -2, dy: -2))
            corner.press(forDuration: 0.2, thenDragTo: corner.withOffset(CGVector(dx: -overflow, dy: 0)))
            let movedBar = window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.02))
            movedBar.press(forDuration: 0.2, thenDragTo: movedBar.withOffset(CGVector(dx: max(0, -window.frame.minX), dy: 0)))
            XCTAssertTrue(waitUntil({ window.frame.maxX <= screen.width }, timeout: 5), "The busy board fits the display: \(window.frame) on \(screen).")
            XCTAssertTrue(waitForStableFrame(card))
        }
        settle()
        capture("board-busy")
        captureElement("element-task-card", card.frame)
        captureElement("element-new-task-button", element("new-task-button").frame)
        XCTAssertGreaterThan(accentShare(of: element("new-task-button")), 0.4, "New Task's bezel is the board's tint.")
        XCTAssertEqual(accentMean(of: element("new-task-button"))?[2] ?? 0, 204, accuracy: 15, "The board's tint is the workspace's blue (#007ACC), not the system accent.")
        captureElement("element-chat-row", element("chat-sidebar-button").frame)
        captureElement("element-done-archive-icon", element("done-archive-button").frame)
        // A Backlog card, whose Send arrow keeps its place without heightening its time row; the
        // Waiting Response card, opaque over its column's tint; and the Codex account, shortened in the middle.
        captureElement("element-backlog-card", element("task-card-\(try taskID(named: "Document the export options"))").frame)
        captureElement("element-waiting-card", element("task-card-\(wording)").frame)
        captureElement("element-agents-account", element("agents-info-codex-account").frame)

        // The task card's menu and the sheets it opens: it opens with its top leading corner at
        // the pointer, each row leads with its icon before a title read from the leading edge, and
        // nothing around it is drawn black (the GTK case checks its menu alike).
        let rename = rightClickCard(profile, opening: "rename-task-menu-item")
        let menu = app.menus.containing(.menuItem, identifier: "rename-task-menu-item").firstMatch
        let pointer = card.frame
        XCTAssertLessThanOrEqual(abs(menu.frame.minX - pointer.midX), 10, "The card menu \(menu.frame) opens at the pointer \(pointer.midX).")
        XCTAssertLessThanOrEqual(abs(menu.frame.minY - pointer.midY), 10, "The card menu \(menu.frame) opens at the pointer \(pointer.midY).")
        let renameRow = popupPixels(menu.frame, bands: [(rename.frame.minY, rename.frame.maxY)])
        assertNoBlackCorners(renameRow.corners, "The task card menu")
        let renameInk = renameRow.runs.first ?? []
        XCTAssertTrue(renameInk.count >= 2 && (10...28).contains(renameInk[0]) && (32...48).contains(renameInk[1]),
                      "The Rename row shows its icon 10–28 points in, then its title 32–48 points in: \(renameInk)")
        captureElement("task-context-menu", menu.frame)
        captureElement("element-menu-row", rename.frame)
        rename.click()
        let renameField = element("rename-task-title-field")
        XCTAssertTrue(renameField.waitToExist(timeout: 5))
        settle()
        capture("rename-sheet")
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(waitForDisappearance(renameField))
        rightClickCard(profile, opening: "edit-task-labels-menu-item").click()
        XCTAssertTrue(element("task-labels").waitToExist(timeout: 5))
        XCTAssertTrue(waitForStableFrame(element("task-labels")))
        settle()
        capture("labels-sheet")
        element("task-labels-close").click()
        XCTAssertTrue(waitForDisappearance(element("task-labels")))
        rightClickCard(profile, opening: "move-task-to-epic-menu-item").click()
        XCTAssertTrue(element("epic-picker").waitToExist(timeout: 5))
        XCTAssertTrue(waitForStableFrame(element("epic-picker")))
        settle()
        capture("add-to-epic")
        element("epic-picker-close").click()
        XCTAssertTrue(waitForDisappearance(element("epic-picker")))
        rightClickCard(profile, opening: "token-stats-task-menu-item").click()
        XCTAssertTrue(element("token-stats-empty").waitToExist(timeout: 10))
        XCTAssertTrue(waitForStableFrame(element("token-stats-empty")))
        settle()
        capture("token-stats")
        element("close-token-stats-button").click()
        XCTAssertTrue(waitForDisappearance(element("token-stats-empty")))

        // The board's panels and popovers.
        element("done-archive-button").click()
        XCTAssertTrue(element("done-archive-task-\(colors.uppercased())").waitToExist(timeout: 10), "The archive lists the done task.")
        XCTAssertTrue(waitForStableFrame(element("done-archive-panel")))
        XCTAssertFalse(element("done-archive-create-pr-\(colors.uppercased())").exists, "A done task without a repository offers no pull request.")
        settle()
        capture("done-archive")
        element("close-done-archive-button").click()
        XCTAssertTrue(waitForDisappearance(element("done-archive-panel")))
        openScheduledTasksPopover()
        XCTAssertTrue(element("scheduled-tasks-empty").waitToExist(timeout: 10))
        settle()
        capture("scheduled-popover-empty")
        // Its lower corners (its top rises past the window) and the window beside its arrow show
        // what lies under it, never black.
        assertNoBlackCorners(Array(popupPixels(app.popovers.firstMatch.frame).corners.suffix(2)), "The Scheduled Tasks popover")
        // Its arrow points at the row, outlined like its border, just past the row's trailing edge.
        let entry = element("plugin-entry-scheduled-tasks").frame
        let arrow = popupPixels(CGRect(x: entry.maxX + 1, y: entry.midY - 4, width: 8, height: 9)).peak
        XCTAssertGreaterThanOrEqual(arrow, 60, "The Scheduled Tasks popover's arrow points at its row, outlined.")
        // The arrow keeps the popover's body off the row; without it the body sits against the row.
        let schedulesSurface = element("plugin-surface-scheduled-tasks").frame
        XCTAssertGreaterThanOrEqual(schedulesSurface.minX - entry.maxX, 12, "The Scheduled Tasks popover's arrow keeps its body off the row: \(schedulesSurface) beside \(entry).")
        let besideArrow = [entry.midY - 13, entry.midY + 9].map { popupPixels(CGRect(x: entry.maxX + 2, y: $0, width: 4, height: 4)).peak }
        assertNoBlackCorners(besideArrow, "The Scheduled Tasks popover beside its arrow")
        closeScheduledTasksPopover()
        _ = try runCLI(["schedule", "set", longTitle, "--prompt", "Summarize the day.", "--repeat", "daily", "--time", "09:00", "--title", "Daily summary"])
        _ = try runCLI(["schedule", "set", shortcuts, "--prompt", "Write the weekly report.", "--repeat", "weekly", "--weekday", "fri", "--time", "17:15", "--title", "Weekly report"])
        openScheduledTasksPopover()
        XCTAssertTrue(element("scheduled-task-row-\(longTitle.uppercased())").waitToExist(timeout: 10), "The popover lists the daily schedule.")
        XCTAssertTrue(element("scheduled-task-row-\(shortcuts.uppercased())").waitToExist(timeout: 10), "The popover lists the weekly schedule.")
        // Each next run reads on the 24-hour clock, as the rule before it does.
        for (id, time) in [(longTitle, "09:00"), (shortcuts, "17:15")] {
            let summary = accessibleLabelOrValue(of: element("scheduled-task-summary-\(id.uppercased())"))
            XCTAssertTrue(summary.contains("at \(time) · Next ") && summary.hasSuffix(" \(time)"), "The next run reads \(time): \(summary)")
        }
        // Repeating schedules are off the board, and off the epic one of them was in.
        XCTAssertTrue(waitUntil({ self.element("epic-waiting-\(epic)").label == "1 waiting" }, timeout: 10), "The epic counts only the task it still shows.")
        for id in [longTitle, shortcuts] { XCTAssertFalse(element("task-card-\(id.uppercased())").exists, "A repeating schedule has no card.") }
        XCTAssertTrue(waitForStableFrame(element("plugin-surface-scheduled-tasks")))
        settle()
        capture("scheduled-popover")
        closeScheduledTasksPopover()
        element("monitors-sidebar").click()
        XCTAssertTrue(element("monitor-new").waitToExist(timeout: 10))
        XCTAssertTrue(element("monitors-empty").waitToExist(timeout: 5))
        settle()
        capture("monitors-popover")
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(waitForDisappearance(element("monitor-new")))

        // The menu bar's Plugins and Debug menus; GTK opens them from its app bar. Their titles
        // share one height, as GTK's app bar draws them, whatever the desktop's theme.
        let pluginsTitle = app.menuBars.menuBarItems["Plugins"], debugTitle = app.menuBars.menuBarItems["Debug"]
        XCTAssertTrue(pluginsTitle.waitToExist(timeout: 10) && debugTitle.waitToExist(timeout: 10))
        XCTAssertEqual(pluginsTitle.frame.height, debugTitle.frame.height, accuracy: 2,
                       "The Plugins and Debug titles share one height: \(pluginsTitle.frame) vs \(debugTitle.frame)")
        for title in ["Playhouse", "View", "Window", "Help", "Edit"] {
            let item = title == "Playhouse" ? app.menuBars.menuBarItems.element(boundBy: 1) : app.menuBars.menuBarItems[title]
            XCTAssertTrue(item.waitToExist(timeout: 5))
            item.click()
            let menu = item.menus.firstMatch
            XCTAssertTrue(menu.waitToExist(timeout: 5))
            attachScreenshot(named: "menu-\(title)", frame: menu.frame)
            if title == "Edit" {
                item.menuItems["Search Tasks"].click()
                XCTAssertTrue(element("board-search-field").waitToExist(timeout: 5))
                element("close-board-search-button").click()
            } else {
                app.typeKey(.escape, modifierFlags: [])
            }
        }
        for (title, row) in [("Plugins", "Plugin Catalog"), ("Debug", "Highlight Native Atoms")] {
            let item = app.menuBars.menuBarItems[title]
            XCTAssertTrue(item.waitToExist(timeout: 10))
            item.click()
            if title == "Debug" {
                XCTAssertTrue(item.menuItems["Import Conversation…"].waitToExist(timeout: 5))
            }
            XCTAssertTrue(item.menuItems[row].waitToExist(timeout: 5), "The \(title) menu offers \(row).")
            // It opens below its title with its whole width on the screen (inside the window on
            // GTK, which opens it from its app bar), and nothing around it is drawn black.
            let menuFrame = item.menus.firstMatch.frame
            let screen = NSScreen.main?.frame.size ?? .zero
            XCTAssertTrue(menuFrame.minX >= 0 && menuFrame.maxX <= screen.width && menuFrame.minY >= item.frame.maxY - 2,
                          "The \(title) menu \(menuFrame) opens below its title on the screen \(screen).")
            if title == "Plugins" {
                // Add Plugin Mode and Plugin Catalog read from one inset.
                // Every built-in plugin's row leads with its icon, then its title.
                let plugins = ["Changes — Conversation sidebar", "Pull request mode — Task card", "Pull requests — Task card",
                               "Agents info — Main sidebar bottom", "Scheduled Tasks — Main sidebar", "Built-in Commands — Headless (slash commands only)"]
                let rows = (["Add Plugin Mode", "Plugin Catalog"] + plugins).map { item.menuItems[$0].frame }
                let pixels = popupPixels(menuFrame, bands: rows.map { ($0.minY, $0.maxY) })
                assertNoBlackCorners(pixels.corners, "The Plugins menu")
                let insets = pixels.runs.prefix(2).map { $0.first ?? -1 }
                XCTAssertTrue(insets.count == 2 && insets.allSatisfy { (12...22).contains($0) } && abs(insets[0] - insets[1]) <= 2,
                              "Add Plugin Mode and Plugin Catalog start 12–22 points in, at one inset: \(insets)")
                for (index, name) in plugins.enumerated() {
                    let plugin = pixels.runs.count == rows.count ? pixels.runs[index + 2] : []
                    XCTAssertTrue(plugin.count >= 2 && (12...22).contains(plugin[0]) && (32...44).contains(plugin[1]),
                                  "The \(name) plugin row shows its icon 12–22 points in, then its title 32–44 points in: \(plugin)")
                }
            }
            captureElement("\(title.lowercased())-menu", menuFrame)
            app.typeKey(.escape, modifierFlags: [])
            // A menu bar menu's rows stay in the accessibility tree once it closes.
            XCTAssertTrue(waitUntil({ !item.menuItems[row].isHittable }, timeout: 5), "Escape closes the \(title) menu.")
        }

        // The Chat row's tooltip.
        let chatRow = element("chat-sidebar-button")
        let tooltip = app.descendants(matching: .helpTag).firstMatch
        // The VM's help tag carries no text, so the tooltip is read on screen (see `assertShortcutHelpText`).
        assertNativeHelpText(for: chatRow, equals: "Open the standalone chat (⇧⌘C)", until: { self.helpTag(tooltip, shows: "Open the standalone chat") })
        // Just below the pointer with its leading edge a little before it, inside the window's leading edge.
        let mouse = NSEvent.mouseLocation, screenHeight = NSScreen.screens.first?.frame.height ?? 0
        let hoverPoint = CGPoint(x: mouse.x, y: screenHeight - mouse.y)
        // AppKit opens the tag where the pointer was when its delay ran out, at any of the points
        // `assertNativeHelpText` moves through (35–65% across the row), not only the last one.
        let hoverSpan = (chatRow.frame.minX + chatRow.frame.width * 0.35)...(chatRow.frame.minX + chatRow.frame.width * 0.65)
        XCTAssertTrue(tooltip.frame.minX >= app.windows["main"].frame.minX && (hoverPoint.y...hoverPoint.y + 32).contains(tooltip.frame.minY)
                      && (min(hoverPoint.x, hoverSpan.lowerBound) - 32...max(hoverPoint.x, hoverSpan.upperBound) + 4).contains(tooltip.frame.minX),
                      "The Chat row's help tag \(tooltip.frame) opens just below and before the pointer \(hoverPoint), inside the window's leading edge.")
        let tooltipPixels = popupPixels(tooltip.frame)
        assertNoBlackCorners(tooltipPixels.corners, "The Chat row's help tag")
        // Its text is near white on its dark gray.
        XCTAssertGreaterThanOrEqual(tooltipPixels.peak, 225, "The Chat row's help tag text is near white.")
        captureElement("chat-tooltip", tooltip.frame)
        settle()

        // A transcript: a user message, the agent's markdown and tool calls, then its question.
        let transcript = try XCTUnwrap((try runCLI(["task", "create", "--title", "Summarize the release checklist", "--prompt", "Fixture task description.",
                                                    "--root", fixture.primary.path, "--provider", "claude"])["result"] as? [String: Any])?["id"] as? String)
        openTask(named: "Summarize the release checklist")
        let composer = element("message-composer")
        XCTAssertTrue(waitUntil({ composer.exists && composer.isHittable }, timeout: 10))
        composer.click()
        composer.typeText("Please show-tool-calls-inline.")
        element("send-message-button").click()
        XCTAssertTrue(waitUntil({
            let history = (try? self.runCLI(["conversation", "history", transcript]))?["result"] as? [String: Any]
            let messages = history?["messages"] as? [[String: Any]] ?? []
            return messages.contains { $0["role"] as? String == "assistant" && $0["phase"] as? String == "final_answer" }
        }, timeout: 40), "The tool-call turn should finish with its answer.")
        XCTAssertTrue(waitUntil({ self.element("send-message-button").exists && composer.isHittable }, timeout: 20))
        composer.click()
        composer.typeText("Ask a structured question.")
        element("send-message-button").click()
        XCTAssertTrue(element("conversation-user-input-request").waitToExist(timeout: 20))
        XCTAssertTrue(waitForStableFrame(element("conversation-user-input-request")))
        settle()
        capture("transcript")
        // The short message's bubble spans the transcript's 620-point message column.
        let bubble = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'user-message-' AND label == %@", "Ask a structured question.")).firstMatch
        XCTAssertTrue(bubble.waitToExist(timeout: 10), "The question's bubble shows.")
        captureElement("element-user-bubble", bubble.frame)
        // Answering ends the turn; then the whole conversation reads from its first message.
        selectQuestionOption(identifier: "ai-question-option-question-1-Blue")
        element("submit-ai-answers-button").click()
        XCTAssertTrue(waitForDisappearance(element("conversation-user-input-request"), timeout: 10), "Submitting answers the question.")
        // Stop is hidden while a question waits, so the provider's runtime tells when the turn ends.
        XCTAssertTrue(waitUntil({
            guard let runtime = (try? self.runCLI(["conversation", "runtime"]))?["result"] as? [String: Any],
                  let task = (try? self.runCLI(["task", "get", transcript]))?["result"] as? [String: Any],
                  let session = task["claudeSessionID"] as? String else { return false }
            return !(runtime["activeThreadIDs"] as? [String] ?? []).contains(session)
        }, timeout: 30), "The answered question ends the turn.")
        XCTAssertTrue(waitUntil({ self.element("send-message-button").exists && !self.element("pause-response-button").exists }, timeout: 10))
        XCTAssertTrue(revealWholeTranscript(), "The whole transcript should load.")
        let firstMessage = app.groups.matching(NSPredicate(format: "label CONTAINS %@", "Please show-tool-calls-inline.")).firstMatch
        for _ in 0..<20 {
            guard !(firstMessage.exists && firstMessage.isHittable) else { break }
            element("conversation-scroll-view").scroll(byDeltaX: 0, deltaY: 600)
        }
        XCTAssertTrue(firstMessage.isHittable, "The first user message should scroll into view.")
        for _ in 0..<5 { element("conversation-scroll-view").scroll(byDeltaX: 0, deltaY: 600) }
        XCTAssertTrue(firstMessage.exists, "The transcript shows its first message at the top.")
        settle()
        capture("transcript-history")
        returnToBoard()

        // The composer while a turn runs, with its Stop button.
        try Data("120".utf8).write(to: URL(fileURLWithPath: claude.path + ".interrupt-hold-seconds"))
        _ = try runCLI(["task", "create", "--title", "Hold the screens turn", "--prompt", "Fixture task description.",
                        "--root", fixture.primary.path, "--provider", "claude"])
        openTask(named: "Hold the screens turn")
        XCTAssertTrue(waitUntil({ composer.exists && composer.isHittable }, timeout: 10))
        composer.click()
        composer.typeText("Hold until stopped.")
        element("send-message-button").click()
        let stop = element("pause-response-button")
        XCTAssertTrue(waitUntil({ FileManager.default.fileExists(atPath: claude.path + ".interrupt-ready") && stop.exists }, timeout: 20))
        XCTAssertTrue(waitForStableFrame(stop))
        settle()
        capture("running-turn")
        captureElement("element-stop-button", stop.frame)
        let glyph = try XCTUnwrap(brightCentroid(of: stop), "The Stop button draws its glyph.")
        XCTAssertEqual(glyph.x, 0.5, accuracy: 0.1, "The stop glyph is centered across its button.")
        XCTAssertEqual(glyph.y, 0.5, accuracy: 0.1, "The stop glyph is centered down its button.")
        stop.click()
        XCTAssertTrue(waitUntil({ FileManager.default.fileExists(atPath: claude.path + ".interrupt-received") }, timeout: 10))
        try Data().write(to: URL(fileURLWithPath: claude.path + ".interrupt-release"))
        XCTAssertTrue(element("send-message-button").waitToExist(timeout: 15), "Stop ends the held turn.")
        returnToBoard()

        // New Task, with the composer's provider and model pickers.
        openNewTaskConversation()
        settle()
        capture("new-task")
        // The closed provider pull-down's title and chevron take the board's tint.
        XCTAssertGreaterThan(accentShare(of: element("conversation-provider-menu")), 0.02, "The provider pull-down is drawn in the board's tint.")
        element("conversation-provider-menu").click()
        XCTAssertTrue(app.menuItems["conversation-provider-claude"].waitToExist(timeout: 5))
        captureElement("provider-picker", app.menus.containing(.menuItem, identifier: "conversation-provider-claude").firstMatch.frame)
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(waitForDisappearance(app.menuItems["conversation-provider-claude"]))
        element("model-picker-menu").click()
        let models = app.popovers.firstMatch
        XCTAssertTrue(element("model-effort-slider").waitToExist(timeout: 5))
        XCTAssertTrue(waitForStableFrame(models))
        captureElement("model-picker", models.frame)
        element("model-picker-menu").click()
        XCTAssertTrue(waitForDisappearance(element("model-effort-slider")))
        returnToBoard()

        // The Plugin Catalog: its own window on macOS, a page of the main window on GTK.
        clickPluginsMenuItem("Plugin Catalog")
        XCTAssertTrue(element("plugin-catalog-atom-Stack").waitToExist(timeout: 10))
        let catalog = app.windows.containing(.any, identifier: "plugin-catalog-atom-Stack").firstMatch
        XCTAssertTrue(waitForStableFrame(catalog))
        settle()
        captureElement("plugin-catalog", catalog.frame)
        app.typeKey("w", modifierFlags: .command)
        XCTAssertTrue(waitForDisappearance(element("plugin-catalog-atom-Stack"), timeout: 10))

        // The Skills page's Rules and MCP tabs, opened from a task as a person does.
        openTask(named: "Review import performance")
        openRulesPage()
        settle()
        capture("skills-rules")
        selectSkillsTab("MCP", picker: "skills-kind-picker")
        XCTAssertTrue(element("mcp-page").waitToExist(timeout: 10))
        XCTAssertTrue(waitUntil({ !self.element("mcp-loading").exists }, timeout: 10))
        settle()
        capture("skills-mcp")
        element("skills-back-button").click()
        XCTAssertTrue(waitForDisappearance(element("skills-page")))
        returnToBoard()
    }

    // case-contract: test_default_parent_settings_read_write_clear_and_validation | The default parent can be read, changed, cleared, and an unavailable path is rejected; a fresh CLI read and repository discovery use the persisted parent. Dark and Light appearance choices persist, the removed PR conflict preference is absent from CLI/XPC and Settings, and appearance changes update the open Settings picker. Clearing the default parent does not change roots already saved on a task. Launching with no folder set opens the Suggestions from prompt, which asks for the folder that holds the user's Git repositories and can't be dismissed: it has no Not Now or close button and Escape leaves it open. Cancelling its folder panel returns to the prompt, and choosing a folder there saves it as the default parent and closes it. With the folder cleared again, no root notice sits above the composer, and a send or a schedule without a folder reopens the prompt, keeping the message as the draft and saving no schedule. Changing the suggestion folder from a conversation's repository picker reopens the picker on the new folder, and it never lists the previous folder's repositories, not even while the new list loads.
    func test_default_parent_settings_read_write_clear_and_validation() throws {
        executionTimeAllowance = 300 // It picks a folder five times through the system open panel, which is slow to drive.
        keepsSuggestionsFolderPrompt = true
        launchApp(defaultParent: nil)
        let initialSettings = try runCLI(["settings", "get"])["result"] as? [String: Any]
        XCTAssertNil(initialSettings?["defaultParentFolder"] as? String)
        // A launch with no folder asks where the repositories are.
        let promptTitle = element("suggestions-folder-prompt-title")
        XCTAssertTrue(promptTitle.waitToExist(timeout: 10), "Launching without a suggestions folder should open the Suggestions from prompt.")
        func chooseFolderInPrompt() throws {
            element("suggestions-folder-prompt-choose-button").click()
            try chooseFolder(in: openFolderPanel, folder: fixture.parent, confirmationButton: "Use This Folder")
            XCTAssertTrue(waitUntil({ !promptTitle.exists && !self.openFolderPanel.exists }, timeout: 10), "Choosing a folder should close the prompt.")
        }
        XCTAssertEqual(pluginText(promptTitle), "Where do your repositories live?")
        XCTAssertFalse(app.sheets.firstMatch.staticTexts["Suggestions from"].exists, "The prompt's question is its only title.")
        let promptMessage = element("suggestions-folder-prompt-message")
        XCTAssertTrue(pluginText(promptMessage).contains("holds all of your Git repositories"), "The prompt should explain which folder to choose.")
        // The prompt can't be dismissed: it offers only Choose Folder…, and Escape leaves it open.
        XCTAssertFalse(element("suggestions-folder-prompt-later-button").exists, "The prompt has no Not Now button.")
        XCTAssertFalse(element("suggestions-folder-prompt-close").exists, "The prompt has no close button.")
        let chooseButton = element("suggestions-folder-prompt-choose-button")
        XCTAssertTrue(chooseButton.exists)
        XCTAssertEqual(app.sheets.firstMatch.buttons.count, 1, "Choose Folder… is the prompt's only button.")
        attachScreenshot(named: "Launch asks for the folder repository suggestions come from")
        attachElementScreenshot(app.sheets.firstMatch, named: "Suggestions from prompt: Choose Folder… only")
        app.typeKey(.escape, modifierFlags: [])
        Thread.sleep(forTimeInterval: 1)
        XCTAssertTrue(promptTitle.exists, "Escape should leave the prompt open.")
        // Cancelling the folder panel comes back to the prompt.
        chooseButton.click()
        XCTAssertTrue(openFolderPanel.waitToExist(timeout: 10), "Choose Folder… should open the folder panel.")
        XCTAssertEqual(app.windows.matching(identifier: "open-panel").count, 1)
        openFolderPanel.buttons["Cancel"].click()
        XCTAssertTrue(promptTitle.waitToExist(timeout: 5), "Cancelling the folder panel should return to the prompt.")
        try chooseFolderInPrompt()
        XCTAssertEqual((try runCLI(["settings", "get"])["result"] as? [String: Any])?["defaultParentFolder"] as? String, fixture.parent.path, "Choosing a folder in the prompt saves it as the default parent.")
        _ = try runCLI(["settings", "clear-parent"])
        openNewTaskConversation()
        XCTAssertEqual(try tasksFromBoardList().count, 1, "New Task should create its pending conversation before folder discovery.")
        XCTAssertFalse(element("repository-root-required-notice").exists, "No root notice sits above the composer.")
        XCTAssertFalse(element("set-conversation-repository-root-button").exists)
        // A send with no folder asks for one instead of sending.
        let composer = element("message-composer")
        let draft = "Needs a suggestions folder first."
        composer.click()
        composer.typeText(draft)
        XCTAssertTrue(element("send-message-button").isEnabled, "Send stays available; it asks for the folder.")
        element("send-message-button").click()
        XCTAssertTrue(promptTitle.waitToExist(timeout: 5), "Sending without a suggestions folder should open the prompt.")
        XCTAssertEqual(composer.value as? String, draft, "The message waits in the composer while the folder is chosen.")
        let draftTaskID = try XCTUnwrap(try tasksFromBoardList().first?["id"] as? String)
        // Scheduling without a folder asks for it too, and saves no schedule.
        try chooseFolderInPrompt()
        _ = try runCLI(["settings", "clear-parent"])
        let send = element("send-message-button")
        _ = openScheduleHint()
        element("schedule-done-button").click()
        XCTAssertTrue(waitForDisappearance(element("schedule-hint")))
        XCTAssertTrue(waitUntil({ send.label == "Schedule task" }, timeout: 5))
        send.click()
        XCTAssertTrue(promptTitle.waitToExist(timeout: 5), "Scheduling without a suggestions folder should open the prompt.")
        XCTAssertNil(try taskRecord(id: draftTaskID)?["schedule"] as? [String: Any], "A schedule refused for want of a folder isn't saved.")
        try chooseFolderInPrompt()
        _ = openScheduleHint()
        element("schedule-remove-button").click()
        XCTAssertTrue(waitForDisappearance(element("schedule-hint")))
        XCTAssertTrue(waitUntil({ send.label == "Send message" }, timeout: 5))
        XCTAssertFalse(element("conversation-repository-search").exists, "Choosing the folder should leave the repo picker closed.")
        composer.click()
        composer.typeKey("a", modifierFlags: .command)
        composer.typeKey(.delete, modifierFlags: [])
        element("add-conversation-repository-button").click()
        XCTAssertTrue(element("conversation-repository-suggestion-primary").waitToExist(timeout: 10), "Choosing a suggestion folder should populate the conversation picker.")
        let parentVisibleToBridge = waitUntil({
            guard let response = try? self.runCLI(["settings", "get"]),
                  let settings = response["result"] as? [String: Any] else { return false }
            return (settings["defaultParentFolder"] as? String) == self.fixture.parent.path
        }, timeout: 5)
        XCTAssertTrue(parentVisibleToBridge, "The selected parent folder should be visible through a fresh CLI/XPC read.")
        let changeSuggestionParent = element("choose-repository-suggestion-parent-button")
        XCTAssertTrue(changeSuggestionParent.waitToExist(timeout: 5), "The picker should keep a Change parent action available after a valid parent has been selected.")
        XCTAssertTrue(changeSuggestionParent.label.localizedCaseInsensitiveContains("Change"))
        changeSuggestionParent.click()
        try chooseFolder(in: openFolderPanel, folder: fixture.alternateParent, confirmationButton: "Use This Folder")
        // Change… closes the picker for the folder panel and reopens it on the new folder, so wait
        // for the reopened picker first: the closed picker lists nothing, which proves nothing. The
        // alternate parent sits inside the first parent, so `alternate` is listed for both; the
        // reopened list must never show the first parent's `primary`, not even while it loads.
        let suggestionParent = element("conversation-repository-suggestion-parent")
        XCTAssertTrue(waitUntil({ suggestionParent.exists && self.pluginText(suggestionParent).contains(self.fixture.alternateParent.lastPathComponent) }, timeout: 10),
                      "The picker should reopen on the new suggestion folder.")
        // Watch the whole reload, until the new folder's list arrives, not just one moment of it.
        var stalePrimaryShown = false
        XCTAssertTrue(waitUntil({
            if self.element("conversation-repository-suggestion-primary").exists { stalePrimaryShown = true }
            return self.element("conversation-repository-suggestion-alternate").exists
        }, timeout: 5), "Changing the parent should refresh the repository suggestions.")
        XCTAssertFalse(stalePrimaryShown, "Suggestions from the previous parent should be replaced, never listed under the new folder while it loads.")
        XCTAssertFalse(element("conversation-repository-suggestion-primary").exists, "The previous parent's suggestions stay gone once the list reloads.")
        XCTAssertTrue(waitUntil({
            guard let response = try? self.runCLI(["settings", "get"]),
                  let settings = response["result"] as? [String: Any] else { return false }
            return (settings["defaultParentFolder"] as? String) == self.fixture.alternateParent.path
        }, timeout: 5), "The changed parent folder should be visible through a fresh CLI/XPC read.")
        element("back-to-board-button").click()
        XCTAssertTrue(element("board-title").waitToExist(timeout: 10))
        XCTAssertEqual(try tasksFromBoardList().count, 0, "Backing out should discard the empty pending conversation.")

        app.typeKey(",", modifierFlags: .command)
        let preferencesWindow = settingsWindow
        XCTAssertTrue(preferencesWindow.waitToExist(timeout: 10), "Workspace Settings did not open.")
        let appearancePicker = preferencesWindow.descendants(matching: .any)
            .matching(identifier: "appearance-picker").firstMatch
        XCTAssertTrue(appearancePicker.waitToExist(timeout: 5), "Workspace Settings should expose the Dark and Light theme choices.")
        XCTAssertFalse(preferencesWindow.descendants(matching: .any).matching(identifier: "pr-conflict-action-picker").firstMatch.exists, "Workspace Settings should no longer expose automatic PR conflict behavior.")
        XCTAssertEqual((try runCLI(["settings", "get"])["result"] as? [String: Any])?["appearance"] as? String, "dark")
        appearancePicker.click()
        let lightChoice = preferencesWindow.menuItems["Light"]
        if lightChoice.waitToExist(timeout: 2) {
            lightChoice.click()
        } else {
            preferencesWindow.buttons["Light"].click()
        }
        XCTAssertEqual((try runCLI(["settings", "get"])["result"] as? [String: Any])?["appearance"] as? String, "light")
        attachScreenshot(named: "Workspace Settings and board in light appearance")
        attachElementScreenshot(preferencesWindow, named: "Workspace Settings in light appearance")
        _ = try runCLI(["settings", "set-appearance", "dark"])
        // The pop-up button reports its visible title ("Dark") as its value.
        XCTAssertTrue(waitUntil({ (appearancePicker.value as? String)?.lowercased() == "dark" }, timeout: 5), "An external CLI write should update the open appearance picker.")
        XCTAssertEqual((try runCLI(["settings", "get"])["result"] as? [String: Any])?["appearance"] as? String, "dark")
        app.typeKey("w", modifierFlags: .command)
        XCTAssertTrue(waitUntil({ !preferencesWindow.exists }, timeout: 5), "Settings should close before checking the workspace canvas.")
        let workspaceCanvas = element("board-columns-scroll-view")
        XCTAssertTrue(workspaceCanvas.waitToExist(timeout: 5), "The board workspace should be visible.")
        assertPixel(workspaceCanvas.screenshot().image, normalizedX: 0.02, normalizedY: 0.5, rgb: (30, 30, 30), accuracy: 20)
        app.typeKey(",", modifierFlags: .command)
        let reopenedPreferences = settingsWindow
        XCTAssertTrue(reopenedPreferences.waitToExist(timeout: 10), "Workspace Settings did not reopen.")
        let chooseParent = reopenedPreferences.descendants(matching: .any)
            .matching(identifier: "choose-default-parent-folder-button").firstMatch
        XCTAssertTrue(chooseParent.waitToExist(timeout: 10))
        chooseParent.click()
        try chooseFolder(in: openFolderPanel, folder: fixture.parent, confirmationButton: "Use This Folder")
        assertText("default-parent-folder-path", equals: fixture.parent.path)
        let saved = try runCLI(["settings", "get"])["result"] as? [String: Any]
        XCTAssertEqual(saved?["defaultParentFolder"] as? String, fixture.parent.path)

        assertCLIError(
            try runCLI(["settings", "set-parent", fixture.missing.path], expectedStatus: 2),
            code: "invalid_argument"
        )
        assertText("default-parent-folder-path", equals: fixture.parent.path)
        try createTaskFixture(title: "Roots survive settings", roots: [fixture.primary.path, fixture.secondary.path])
        reopenedPreferences.descendants(matching: .any)
            .matching(identifier: "clear-default-parent-folder-button").firstMatch.click()
        let cleared = try runCLI(["settings", "get"])["result"] as? [String: Any]
        XCTAssertNil(cleared?["defaultParentFolder"] as? String)
        assertText("default-parent-folder-path", equals: "No folder selected")
        XCTAssertTrue(reopenedPreferences.staticTexts["Suggestions from"].exists, "Settings names the folder Suggestions from.")
        XCTAssertFalse(reopenedPreferences.staticTexts["Repository root"].exists)
        attachScreenshot(named: "Workspace settings can be changed and cleared")
        app.typeKey("w", modifierFlags: .command)
        XCTAssertTrue(waitUntil({ !reopenedPreferences.exists }, timeout: 5), "Settings should close before the next UI case launches.")
        XCTAssertTrue(element("board-title").exists, "The main board should remain open when Settings closes.")
        // Roots already saved on a task survive clearing the default parent.
        openTask(named: "Roots survive settings")
        assertOrderedRoots([fixture.primary.path, fixture.secondary.path])
        let roots = try runCLI(["task", "roots", "get", try taskID(named: "Roots survive settings")])["result"] as? [String: Any]
        XCTAssertEqual(roots?["roots"] as? [String], [fixture.primary.path, fixture.secondary.path])
        element("back-to-board-button").click()
    }
    // case-contract: test_repository_suggestions_skip_nested_repositories_and_symlinks | The configured-root workspace repos list API returns top-level Git repositories while excluding nested repositories and symlink targets. The conversation picker shows those suggestions, filters by repository name or parent path, and reports no matches for non-repository folders.
    func test_repository_suggestions_skip_nested_repositories_and_symlinks() throws {
        launchApp(defaultParent: fixture.parent.path)
        let configuredRoot = fixture.parent
        _ = try runCLI(["settings", "set-parent", configuredRoot.path])
        let listed = try runCLI(["workspace", "repos", "list"])["result"] as? [String: Any]
        let expectedRepositories = [fixture.primary.path, fixture.secondary.path, fixture.alternate.path, fixture.changes.path].sorted()
        XCTAssertEqual(listed?["root"] as? String, configuredRoot.path)
        XCTAssertEqual(listed?["repositories"] as? [String], expectedRepositories)
        XCTAssertFalse((listed?["repositories"] as? [String] ?? []).contains(fixture.nested.path))
        XCTAssertFalse((listed?["repositories"] as? [String] ?? []).contains(fixture.linkedOutside.path))

        let result = try runCLI(["workspace", "suggest", "--parent", fixture.parent.path])["result"] as? [String: Any]
        XCTAssertEqual(result?["repositories"] as? [String], expectedRepositories)

        openNewTaskConversation()
        element("add-conversation-repository-button").click()
        let search = element("conversation-repository-search")
        XCTAssertTrue(element("conversation-repository-suggestion-primary").waitToExist(timeout: 10))
        XCTAssertFalse(element("conversation-repository-suggestion-nested").exists, "Nested Git folders should not be suggested.")
        XCTAssertFalse(element("conversation-repository-suggestion-linked-outside").exists, "Symlink targets should not be suggested.")
        replaceText(search, with: "primary")
        XCTAssertTrue(element("conversation-repository-suggestion-primary").waitToExist(timeout: 10))
        XCTAssertFalse(element("conversation-repository-suggestion-secondary").exists, "Search should filter suggestions by repository name.")
        replaceText(search, with: "linked-outside")
        XCTAssertTrue(app.staticTexts["No matching repositories."].waitToExist(timeout: 5))
        replaceText(search, with: "group")
        XCTAssertTrue(element("conversation-repository-suggestion-secondary").waitToExist(timeout: 5), "A path-only query should find a repository inside a matching parent folder.")
        XCTAssertFalse(element("conversation-repository-suggestion-primary").exists)
        replaceText(search, with: "changes")
        XCTAssertTrue(element("conversation-repository-suggestion-changes").exists)
        element("back-to-board-button").click()
        assertScreenshotIfVisible(named: "Repository suggestions exclude nested and symlinked folders")
    }
    // case-contract: test_new_task_remembers_last_selected_repositories | The CLI reads and writes ordered last-selected repositories across fresh XPC connections; repository batches prepare managed worktrees in order, use task-title-derived branches and main/main merge settings, and set the active task roots to those worktrees. The selected source repository list remains saved and applies to subsequent tasks. Invalid repository paths are rejected without changing the saved preference. In the UI, a new conversation automatically attaches saved repositories in order while the picker stays closed and the composer remains focused; while they are still attaching, its empty-state heading already names them and offers no add-repository prompt, and attaching them runs no Git, leaving their branch-from and merge target undecided. Opening the picker and choosing another suggestion adds it to the ordered context and saved selection for subsequent conversations. Each saved selection also feeds a newest-first recent repository history of up to twenty repositories that keeps repositories after they are removed from the selection; the task repository recent command lists those that still exist and are not attached to the task, and rejects an unknown task. In the UI, attached repositories appear as large chips carrying a remove badge and the header shows no suggestion chips; removing a repository through its badge makes the add-repository picker list it under Recent before anything is typed, clicking it adds it back to the task and saved selection, and typing a query replaces the recent list with the regular search suggestions.
    func test_new_task_remembers_last_selected_repositories() throws {
        launchApp(defaultParent: fixture.parent.path)
        _ = try runCLI(["settings", "set-last-repositories", "--repo", fixture.secondary.path, "--repo", fixture.primary.path])

        // Holding the repository's allocation lock keeps the saved repositories attaching, so the
        // heading is seen while they are still on their way rather than after they landed.
        let allocationLock = try RepositoryAllocationLockBarrier(dataDirectory: dataDirectory, repositoryURL: fixture.secondary)
        var allocationLockReleased = false
        defer {
            if !allocationLockReleased { try? allocationLock.release() }
        }
        openNewTaskConversation()
        XCTAssertFalse(element("conversation-repository-search").exists, "Saved repositories should apply without opening the picker.")
        let attachingTask = try XCTUnwrap(tasksFromBoardList().first)
        XCTAssertEqual((attachingTask["repositoryWorktrees"] as? [Any])?.count, 0, "The saved repositories should still be attaching.")
        let heading = element("empty-conversation-repository-title")
        XCTAssertTrue(heading.waitToExist(timeout: 5))
        XCTAssertEqual(accessibleLabelOrValue(of: heading), "secondary · primary",
                       "While the saved repositories attach, the heading names them instead of No repository selected.")
        XCTAssertFalse(element("empty-conversation-add-repository-button").exists, "No add-repository prompt while the saved repositories attach.")
        attachScreenshot(named: "A new task names its saved repositories while they attach")
        try allocationLock.release()
        allocationLockReleased = true
        XCTAssertTrue(element("conversation-repository-badge-secondary").waitToExist(timeout: 10))
        XCTAssertTrue(element("conversation-repository-badge-primary").waitToExist(timeout: 10))
        XCTAssertEqual(accessibleLabelOrValue(of: heading), "secondary · primary")
        let firstTask = try XCTUnwrap(tasksFromBoardList().first)
        let firstTaskID = try XCTUnwrap(firstTask["id"] as? String)
        let firstRoots = try XCTUnwrap(firstTask["workspaceRoots"] as? [String])
        let firstRepositories = try XCTUnwrap(firstTask["repositoryWorktrees"] as? [[String: Any]])
        XCTAssertEqual(firstRoots, [fixture.secondary.path, fixture.primary.path])
        XCTAssertEqual(firstRepositories.map { $0["repositoryPath"] as? String }, [fixture.secondary.path, fixture.primary.path])
        XCTAssertEqual(firstRepositories.map { $0["branch"] as? String }, ["auto", "auto"])
        // Attaching ran no Git: the defaults wait until a chip opens or the task starts.
        XCTAssertEqual(firstRepositories.map { $0["branchFrom"] as? String }, ["", ""])
        XCTAssertEqual(firstRepositories.map { $0["mergeTarget"] as? String }, [nil, nil])
        assertLastSelectedRepositories([fixture.secondary.path, fixture.primary.path])
        element("back-to-board-button").click()
        assertCLIError(try runCLI(["task", "get", firstTaskID], expectedStatus: 3), code: "not_found")

        openNewTaskConversation()
        XCTAssertTrue(element("conversation-repository-badge-secondary").waitToExist(timeout: 10))
        XCTAssertTrue(element("conversation-repository-badge-primary").exists)
        element("add-conversation-repository-button").click()
        let overrideSearch = element("conversation-repository-search")
        XCTAssertTrue(overrideSearch.waitToExist(timeout: 5))
        replaceText(overrideSearch, with: "alternate")
        XCTAssertTrue(element("conversation-repository-suggestion-alternate").waitToExist(timeout: 10))
        overrideSearch.typeKey(.downArrow, modifierFlags: [])
        overrideSearch.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(element("conversation-repository-badge-alternate").waitToExist(timeout: 10))
        let expandedSelection = [fixture.secondary.path, fixture.primary.path, fixture.alternate.path]
        assertLastSelectedRepositories(expandedSelection)

        let quickAddTaskID = try XCTUnwrap(tasksFromBoardList().first?["id"] as? String)
        let alternateBadge = element("conversation-repository-badge-alternate")
        let primaryBadge = element("conversation-repository-badge-primary")
        let alternateRemove = element("remove-conversation-repository-alternate")
        XCTAssertFalse(element("conversation-recent-repositories").exists, "The header should not show recent suggestion chips.")
        XCTAssertTrue(alternateRemove.exists, "Each attached repository chip should carry its own remove badge.")
        XCTAssertGreaterThanOrEqual(alternateBadge.frame.height, 28, "Attached repository chips should be prominent.")
        // #173 enlarged the badge to a 20 pt target; it is still a corner badge, not a full button.
        XCTAssertGreaterThanOrEqual(alternateRemove.frame.width, 20, "The remove badge should be an easy target.")
        XCTAssertLessThanOrEqual(alternateRemove.frame.width, 22, "The remove badge should stay a small corner badge.")
        XCTAssertGreaterThan(alternateRemove.frame.midX, alternateBadge.frame.midX, "The remove badge should sit on the chip's trailing corner.")
        XCTAssertLessThan(alternateRemove.frame.midY, alternateBadge.frame.midY, "The remove badge should sit on the chip's top corner.")
        attachScreenshot(named: "Attached repositories as large chips with remove badges")
        alternateRemove.click()
        XCTAssertTrue(waitForDisappearance(alternateBadge, timeout: 10), "The remove badge should detach the repository.")
        element("remove-conversation-repository-primary").click()
        XCTAssertTrue(waitForDisappearance(primaryBadge, timeout: 10))
        XCTAssertFalse(element("conversation-recent-repositories").exists, "Removed repositories should not reappear as header chips.")
        assertLastSelectedRepositories([fixture.secondary.path])
        XCTAssertEqual(
            (try runCLI(["task", "repository", "recent", quickAddTaskID])["result"] as? [String: Any])?["repositories"] as? [String],
            [fixture.primary.path, fixture.alternate.path]
        )

        element("add-conversation-repository-button").click()
        let recentSearch = element("conversation-repository-search")
        XCTAssertTrue(recentSearch.waitToExist(timeout: 5))
        let recentHeader = element("conversation-repository-recent-header")
        let recentPrimary = element("conversation-repository-recent-primary")
        let recentAlternate = element("conversation-repository-recent-alternate")
        XCTAssertTrue(recentHeader.waitToExist(timeout: 5), "Before typing, the picker should list recent repositories.")
        XCTAssertTrue(recentPrimary.exists)
        XCTAssertTrue(recentAlternate.exists)
        XCTAssertLessThan(recentPrimary.frame.minY, recentAlternate.frame.minY, "Recent repositories should be ordered newest first.")
        XCTAssertFalse(element("conversation-repository-recent-secondary").exists, "An attached repository is not offered again.")
        XCTAssertFalse(element("conversation-repository-suggestion-changes").exists, "The search suggestions wait until something is typed.")
        attachScreenshot(named: "Add repository picker lists recent repositories before typing", fullScreen: true)
        replaceText(recentSearch, with: "alt")
        XCTAssertTrue(element("conversation-repository-suggestion-alternate").waitToExist(timeout: 5), "Typing should switch to the regular search suggestions.")
        XCTAssertFalse(recentHeader.exists, "Typing should replace the recent list.")
        XCTAssertFalse(recentAlternate.exists)
        attachScreenshot(named: "Typing switches the picker to search suggestions", fullScreen: true)
        recentSearch.typeKey("a", modifierFlags: .command)
        recentSearch.typeKey(XCUIKeyboardKey.delete.rawValue, modifierFlags: [])
        XCTAssertTrue(recentPrimary.waitToExist(timeout: 5), "Clearing the search should bring the recent list back.")
        recentPrimary.click()
        XCTAssertTrue(primaryBadge.waitToExist(timeout: 10), "Clicking a recent repository should add it immediately.")
        XCTAssertTrue(waitForDisappearance(recentSearch), "Adding a recent repository should close the picker.")
        element("add-conversation-repository-button").click()
        XCTAssertTrue(recentAlternate.waitToExist(timeout: 5))
        XCTAssertFalse(recentPrimary.exists, "A re-added repository leaves the recent list.")
        recentAlternate.click()
        XCTAssertTrue(alternateBadge.waitToExist(timeout: 10), "Clicking a recent repository should add it immediately.")
        attachScreenshot(named: "Recent repositories re-added as attached chips")
        // The badge appears before the saved selection is written, so wait for the write.
        XCTAssertTrue(waitUntil({
            ((try? self.runCLI(["settings", "get"]))?["result"] as? [String: Any])?["lastSelectedRepositories"] as? [String] == expandedSelection
        }, timeout: 10), "Re-adding recent repositories should restore the saved selection order.")
        XCTAssertEqual(try XCTUnwrap(tasksFromBoardList().first?["workspaceRoots"] as? [String]), expandedSelection)
        element("back-to-board-button").click()

        openNewTaskConversation()
        XCTAssertFalse(element("conversation-repository-search").exists)
        XCTAssertTrue(element("conversation-repository-badge-secondary").waitToExist(timeout: 10))
        XCTAssertTrue(element("conversation-repository-badge-primary").exists)
        XCTAssertTrue(element("conversation-repository-badge-alternate").waitToExist(timeout: 10))
        XCTAssertEqual(try XCTUnwrap(tasksFromBoardList().first?["workspaceRoots"] as? [String]), expandedSelection)
        element("back-to-board-button").click()
        assertScreenshotIfVisible(named: "New conversation restores and remembers repository choices")
    }
    // case-contract: test_new_task_repository_restore_is_atomic_on_invalid_default | Applying an ordered repository batch with a valid repository followed by an empty Git repository fails without mutation: the CLI reports invalid_argument and fresh reads show no repository attachments or workspace roots; New Task automatically applies saved repositories; an invalid batch shows an error, attaches neither repository, keeps roots empty, preserves the saved order, and leaves the picker closed by default.
    func test_new_task_repository_restore_is_atomic_on_invalid_default() throws {
        launchApp(defaultParent: fixture.parent.path)
        let savedDefaults = [fixture.primary.path, fixture.emptyGitRepository.path]
        let preferenceUpdate = try runCLI([
            "settings", "set-last-repositories",
            "--repo", savedDefaults[0],
            "--repo", savedDefaults[1],
        ])
        XCTAssertEqual(preferenceUpdate["ok"] as? Bool, true)

        openNewTaskConversation()
        let search = element("conversation-repository-search")
        XCTAssertTrue(element("codex-chat-error").waitToExist(timeout: 10), "The failed saved-repository batch should display an error.")
        XCTAssertFalse(search.exists, "A failed default restore should not open the repository picker.")
        XCTAssertFalse(element("conversation-repository-badge-primary").exists, "The first valid repository must not remain attached after the batch fails.")
        XCTAssertFalse(element("conversation-repository-badge-empty-git-repo").exists)

        let task = try XCTUnwrap(tasksFromBoardList().first, "New Task should create its empty conversation before restoring repositories.")
        let taskID = try XCTUnwrap(task["id"] as? String)
        let freshTask = try XCTUnwrap(taskRecord(id: taskID))
        XCTAssertEqual(freshTask["workspaceRoots"] as? [String], [], "The failed batch must leave the task without roots.")
        XCTAssertEqual((freshTask["repositoryWorktrees"] as? [[String: Any]])?.count, 0, "The failed batch must leave the task without repository attachments.")
        let settings = try runCLI(["settings", "get"])["result"] as? [String: Any]
        XCTAssertEqual(settings?["lastSelectedRepositories"] as? [String], savedDefaults, "A failed restore must preserve the user's ordered repository defaults.")

        element("back-to-board-button").click()
        assertScreenshotIfVisible(named: "Failed repository restore leaves the empty new conversation unchanged")
    }
    // case-contract: test_import_conversation_codex | Import Conversation links a Codex rollout to one Waiting Response task and preserves its thread ID.
    func test_import_conversation_codex() throws {
        try checkImportSession("codex")
    }

    // case-contract: test_import_conversation_claude | Import Conversation replays the Claude prompt and answer and preserves the session ID on the Waiting Response task.
    func test_import_conversation_claude() throws {
        try checkImportSession("claude")
    }

    // case-contract: test_import_conversation_invalid | Canceling Import Conversation or choosing an invalid session leaves the board unchanged. Invalid files report an error.
    func test_import_conversation_invalid() throws {
        try checkImportSession("invalid")
    }

    private func checkImportSession(_ kind: String) throws {
        launchApp(defaultParent: fixture.parent.path)
        let file = fixture.parent.appendingPathComponent("session.jsonl")
        let identifier = kind + "-example"
        let records: [[String: Any]]
        switch kind {
        case "codex":
            records = [["type": "session_meta", "payload": ["id": identifier, "cwd": fixture.parent.path]]]
        case "claude":
            records = [
                ["type": "user", "sessionId": identifier, "cwd": fixture.parent.path,
                 "message": ["role": "user", "content": "Imported question"]],
                ["type": "assistant", "message": ["role": "assistant", "id": "answer",
                    "content": [["type": "text", "text": "Imported answer"]]]]
            ]
        default: records = [[:]]
        }
        let lines = try records.map { String(decoding: try JSONSerialization.data(withJSONObject: $0), as: UTF8.self) }
        try lines.joined(separator: "\n").write(to: file, atomically: true, encoding: .utf8)
        // NSOpenPanel.runModal presents a dialog. The nonmodal attach picker is a window.
        let picker = app.dialogs["open-panel"].firstMatch
        func openImport() {
            let debug = app.menuBars.menuBarItems["Debug"]
            debug.click()
            debug.menuItems["Import Conversation…"].click()
            XCTAssertTrue(picker.waitToExist(timeout: 10))
        }
        if kind == "invalid" {
            openImport()
            picker.buttons["Cancel"].click()
            XCTAssertTrue(waitForDisappearance(picker, timeout: 5))
            XCTAssertTrue(try boardTaskRecords().isEmpty)
        }
        openImport()
        attachScreenshot(named: "Import picker", within: picker)
        // The open dialog can be visible before it becomes key, just as in chooseFolder.
        let field = app.sheets.firstMatch.textFields.firstMatch
        for _ in 0..<3 {
            picker.typeKey("g", modifierFlags: [.command, .shift])
            if field.waitToExist(timeout: 3) { break }
        }
        XCTAssertTrue(field.exists)
        field.click()
        field.typeKey("a", modifierFlags: .command)
        field.typeText(file.path)
        field.typeKey(.return, modifierFlags: [])
        let confirm = picker.buttons["Open"]
        if waitUntil({ confirm.exists && confirm.isEnabled }, timeout: 5) { confirm.click() }
        let message = kind == "invalid" ? "Couldn't import the conversation" : "Conversation imported"
        XCTAssertTrue(app.staticTexts[message].firstMatch.waitToExist(timeout: 10))
        attachScreenshot(named: "Import result")
        app.buttons["OK"].firstMatch.click()
        let tasks = try boardTaskRecords()
        if kind == "invalid" {
            XCTAssertTrue(tasks.isEmpty)
            return
        }
        XCTAssertEqual(tasks.count, 1)
        let id = try XCTUnwrap(tasks.first?["id"] as? String)
        let title = element("task-title-\(id)")
        XCTAssertTrue(title.waitToExist(timeout: 10))
        XCTAssertEqual(element("task-card-\(id)").label, "Imported: \(identifier)")
        let task = try XCTUnwrap(try runCLI(["task", "get", id])["result"] as? [String: Any])
        XCTAssertEqual(task[kind == "codex" ? "codexThreadID" : "claudeSessionID"] as? String, identifier)
        XCTAssertEqual(task["status"] as? String, "Waiting Response")
        attachScreenshot(named: "Imported task", around: [element("task-card-\(id)")])
        if kind == "claude" {
            XCTAssertEqual(try historyTexts(taskID: id), ["Imported question", "Imported answer"])
            clickTaskCardTitle(element("task-card-\(id)"))
            XCTAssertTrue(waitUntil({ self.transcriptContains("Imported question") && self.transcriptContains("Imported answer") }, timeout: 10))
            attachScreenshot(named: "Replayed Claude session")
        }
    }
}
